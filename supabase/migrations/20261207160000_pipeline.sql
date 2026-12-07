-- Geschichten-Pipeline: Orte vor dem Fahrzeug finden, streng auswählen, schreiben, vertonen, cachen.
-- Ändert keine bestehenden Daten. Alles hier schreibt nur die Edge Function `generate-ahead`
-- mit der Service-Rolle; die App sieht weiterhin nur veröffentlichte Geschichten mit Audio.

-- Herkunft der Geschichten
alter table public.places  add column if not exists source     text;      -- 'wikipedia-de'
alter table public.places  add column if not exists source_id  text;      -- Wikipedia-pageid
alter table public.places  add column if not exists wikidata   text;
create unique index if not exists places_source_uidx on public.places(source, source_id) where source is not null;

alter table public.stories add column if not exists origin          text not null default 'stilbuch'; -- 'stilbuch' | 'pipeline'
alter table public.stories add column if not exists source_url      text;
alter table public.stories add column if not exists quality_score   int;   -- 1–10, Urteil des Modells
alter table public.stories add column if not exists hook            text;  -- worum es im Kern geht (ein Satz)
alter table public.stories add column if not exists radius_m        int;   -- aus welcher Entfernung die Geschichte passt
alter table public.stories add column if not exists generated_model text;

-- Zellen (~6,7 × 6,7 km), die schon nach Orten abgesucht wurden. Spart doppelte Suche und Triage.
create table if not exists public.scan_cells (
  cell        text primary key,              -- 'lat_idx:lon_idx'
  scanned_at  timestamptz not null default now(),
  found       int not null default 0,
  shortlisted int not null default 0
);

-- Jeder gefundene Ort mit Entscheidung. Auch Absagen werden gespeichert („lieber schweigen als langweilen“),
-- damit derselbe langweilige Ort nicht bei jeder Fahrt neu geprüft wird.
create table if not exists public.place_candidates (
  id          uuid primary key default gen_random_uuid(),
  source      text not null,
  source_id   text not null,
  title       text not null,
  description text,
  location    extensions.geography(Point, 4326) not null,
  cell        text,
  status      text not null default 'new' check (status in
                ('new','skipped','shortlisted','claimed','rejected','drafted','done','failed')),
  reason      text,                          -- Begründung der Triage bzw. des Urteils
  score       int,
  attempts    int not null default 0,
  story_id    uuid references public.stories(id) on delete set null,
  updated_at  timestamptz not null default now(),
  unique (source, source_id)
);
create index if not exists place_candidates_location_idx on public.place_candidates using gist (location);
create index if not exists place_candidates_status_idx on public.place_candidates(status);

-- Verbrauch (Zeichen für TTS, Tokens für Claude) – Grundlage für das Tageslimit.
create table if not exists public.generation_log (
  id          bigint generated always as identity primary key,
  created_at  timestamptz not null default now(),
  kind        text not null,                 -- 'tts' | 'llm' | 'error'
  candidate   uuid references public.place_candidates(id) on delete set null,
  chars       int,
  input_tokens  int,
  output_tokens int,
  ms          int,
  detail      jsonb
);
create index if not exists generation_log_created_idx on public.generation_log(created_at);

alter table public.scan_cells       enable row level security;
alter table public.place_candidates enable row level security;
alter table public.generation_log   enable row level security;
-- Keine Policies: nur die Service-Rolle (umgeht RLS) liest und schreibt.

-- Kandidaten im Umkreis inkl. Status (für die Planung einer Runde).
create or replace function public.pipeline_candidates_near(p_lat double precision, p_lon double precision, p_radius_m double precision)
returns table (id uuid, source_id text, title text, description text, status text, reason text,
               lat double precision, lon double precision, attempts int, updated_at timestamptz)
language sql stable security invoker set search_path = public, extensions as $$
  select c.id, c.source_id, c.title, c.description, c.status, c.reason,
         st_y(c.location::geometry), st_x(c.location::geometry), c.attempts, c.updated_at
  from public.place_candidates c
  where st_dwithin(c.location, st_setsrid(st_makepoint(p_lon, p_lat), 4326)::geography, p_radius_m);
$$;

-- Bestehende Geschichten im Umkreis (damit keine Dopplungen entstehen).
create or replace function public.pipeline_stories_near(p_lat double precision, p_lon double precision, p_radius_m double precision)
returns table (story_id uuid, title text, place_name text, hook text, tags text[], status text)
language sql stable security invoker set search_path = public, extensions as $$
  select s.id, s.title, p.name, s.hook, s.tags, s.status
  from public.stories s join public.places p on p.id = s.place_id
  where st_dwithin(p.location, st_setsrid(st_makepoint(p_lon, p_lat), 4326)::geography, p_radius_m)
    and s.status <> 'archived';
$$;

-- Atomar beanspruchen, damit zwei gleichzeitige Aufrufe nicht denselben Ort bearbeiten.
-- Hängengebliebene Arbeit (> 10 min) und Fehlschläge (max. 3 Versuche) dürfen erneut.
create or replace function public.pipeline_claim(p_ids uuid[], p_statuses text[])
returns setof public.place_candidates
language sql volatile security invoker set search_path = public as $$
  update public.place_candidates c
     set status = 'claimed', attempts = c.attempts + 1, updated_at = now()
   where c.id = any(p_ids)
     and c.attempts < 3
     and (c.status = any(p_statuses)
          or (c.status in ('claimed','failed') and c.updated_at < now() - interval '10 minutes'))
  returning c.*;
$$;

-- Fertige Geschichte in einem Rutsch speichern: Ort, Geschichte, Auslösepunkt (Kreis um den Ort,
-- jede Fahrtrichtung) und – falls vorhanden – Audio. Gibt die story_id zurück.
create or replace function public.pipeline_save_story(
  p_candidate uuid, p_slug text, p_title text, p_body text, p_tags text[], p_tone text,
  p_hook text, p_score int, p_radius_m int, p_source_url text, p_model text, p_place_name text,
  p_status text,
  p_audio_hash text default null, p_audio_model text default null, p_voice_id text default null,
  p_storage_path text default null, p_duration_s numeric default null, p_bytes int default null)
returns uuid
language plpgsql volatile security invoker set search_path = public, extensions as $$
declare
  c public.place_candidates;
  v_place uuid;
  v_story uuid;
begin
  select * into c from public.place_candidates where id = p_candidate for update;
  if not found then raise exception 'Kandidat % fehlt', p_candidate; end if;

  insert into public.places (slug, name, location, source, source_id)
  values ('wp-' || c.source_id, p_place_name, c.location, c.source, c.source_id)
  on conflict (slug) do update set name = excluded.name
  returning id into v_place;

  if c.story_id is not null then
    update public.stories set title = p_title, body = p_body, tags = p_tags, tone = p_tone, hook = p_hook,
           quality_score = p_score, radius_m = p_radius_m, source_url = p_source_url,
           generated_model = p_model, status = p_status
     where id = c.story_id returning id into v_story;
  end if;
  if v_story is null then
    insert into public.stories (place_id, slug, title, body, tags, tone, status, origin, source_url,
                                quality_score, hook, radius_m, generated_model)
    values (v_place, p_slug, p_title, p_body, p_tags, p_tone, p_status, 'pipeline', p_source_url,
            p_score, p_hook, p_radius_m, p_model)
    returning id into v_story;
    insert into public.story_triggers (story_id, location, radius_m, bearing_deg, route_ref)
    values (v_story, c.location, p_radius_m, null, 'pipeline');
  else
    update public.story_triggers set radius_m = p_radius_m where story_id = v_story;
  end if;

  if p_audio_hash is not null then
    insert into public.audio_assets (hash, story_id, provider, model, voice_id, storage_path, duration_s, bytes)
    values (p_audio_hash, v_story, 'elevenlabs', p_audio_model, p_voice_id, p_storage_path, p_duration_s, p_bytes)
    on conflict (hash) do nothing;
  end if;

  update public.place_candidates
     set status = case when p_audio_hash is null then 'drafted' else 'done' end,
         story_id = v_story, score = p_score, updated_at = now()
   where id = p_candidate;
  return v_story;
end;
$$;

-- Nur die Service-Rolle darf die Pipeline-Funktionen aufrufen.
revoke all on function public.pipeline_candidates_near(double precision, double precision, double precision) from public, anon, authenticated;
revoke all on function public.pipeline_stories_near(double precision, double precision, double precision) from public, anon, authenticated;
revoke all on function public.pipeline_claim(uuid[], text[]) from public, anon, authenticated;
revoke all on function public.pipeline_save_story(uuid, text, text, text, text[], text, text, int, int, text, text, text, text, text, text, text, text, numeric, int) from public, anon, authenticated;
grant execute on function public.pipeline_candidates_near(double precision, double precision, double precision) to service_role;
grant execute on function public.pipeline_stories_near(double precision, double precision, double precision) to service_role;
grant execute on function public.pipeline_claim(uuid[], text[]) to service_role;
grant execute on function public.pipeline_save_story(uuid, text, text, text, text[], text, text, int, int, text, text, text, text, text, text, text, text, numeric, int) to service_role;
grant all on public.scan_cells, public.place_candidates, public.generation_log to service_role;
