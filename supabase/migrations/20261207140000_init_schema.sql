-- Roadtrip-Reiseführer: Grundschema
-- Orte, Geschichten, vertonte Audiodateien (inhaltsadressiert) und Auslösepunkte.

create extension if not exists postgis with schema extensions;

-- Ein Ort, über den es eine oder mehrere Geschichten gibt.
create table public.places (
  id            uuid primary key default gen_random_uuid(),
  slug          text not null unique,
  name          text not null,
  location      extensions.geography(Point, 4326) not null,
  created_at    timestamptz not null default now()
);
create index places_location_idx on public.places using gist (location);

-- Eine Geschichte (Text). Mehrere Geschichten je Ort sind erlaubt.
create table public.stories (
  id            uuid primary key default gen_random_uuid(),
  place_id      uuid not null references public.places(id) on delete cascade,
  slug          text not null unique,
  title         text not null,
  body          text not null,
  language      text not null default 'de',
  tags          text[] not null default '{}',
  tone          text,
  status        text not null default 'published' check (status in ('draft','published','archived')),
  source_number int,                       -- Nummer im Stilbuch (Probegeschichten)
  created_at    timestamptz not null default now()
);
create index stories_place_idx on public.stories(place_id);

-- Vertonung einer Geschichte. Der Schlüssel ist ein Hash aus Modell, Stimme und Text,
-- also gleicher Text + gleiche Stimme + gleiches Modell = gleiche Datei (Cache).
-- hash = sha256(model || '|' || voice_id || '|' || body), hex.
create table public.audio_assets (
  hash          text primary key check (hash ~ '^[0-9a-f]{64}$'),
  story_id      uuid not null references public.stories(id) on delete cascade,
  provider      text not null default 'elevenlabs',
  model         text not null,
  voice_id      text not null,
  storage_path  text not null unique,      -- Pfad im Bucket "audio", z. B. "<hash>.mp3"
  duration_s    numeric,
  bytes         int,
  created_at    timestamptz not null default now()
);
create index audio_assets_story_idx on public.audio_assets(story_id);

-- Wo eine Geschichte losgehen soll: ein Punkt auf der Straße, in Fahrtrichtung.
-- bearing_deg null = in jeder Richtung.
create table public.story_triggers (
  id                    uuid primary key default gen_random_uuid(),
  story_id              uuid not null references public.stories(id) on delete cascade,
  location              extensions.geography(Point, 4326) not null,
  radius_m              int not null default 250,
  bearing_deg           int check (bearing_deg between 0 and 359),
  bearing_tolerance_deg int not null default 70,
  route_ref             text,              -- z. B. 'A8 München → Salzburg'
  route_km              numeric,
  created_at            timestamptz not null default now()
);
create index story_triggers_location_idx on public.story_triggers using gist (location);
create index story_triggers_story_idx on public.story_triggers(story_id);

-- Alles, was die App für die Umgebung braucht, in einem Aufruf.
create or replace function public.triggers_near(p_lat double precision, p_lon double precision, p_radius_m double precision default 60000)
returns table (
  trigger_id            uuid,
  story_id              uuid,
  story_slug            text,
  title                 text,
  place_name            text,
  tags                  text[],
  lat                   double precision,
  lon                   double precision,
  radius_m              int,
  bearing_deg           int,
  bearing_tolerance_deg int,
  route_km              numeric,
  audio_hash            text,
  audio_path            text,
  duration_s            numeric
)
language sql
stable
security invoker
set search_path = public, extensions
as $$
  select t.id, s.id, s.slug, s.title, p.name, s.tags,
         extensions.st_y(t.location::extensions.geometry), extensions.st_x(t.location::extensions.geometry),
         t.radius_m, t.bearing_deg, t.bearing_tolerance_deg, t.route_km,
         a.hash, a.storage_path, a.duration_s
  from public.story_triggers t
  join public.stories s on s.id = t.story_id and s.status = 'published'
  join public.places p on p.id = s.place_id
  join lateral (
    select * from public.audio_assets aa where aa.story_id = s.id order by aa.created_at desc limit 1
  ) a on true
  where extensions.st_dwithin(t.location, extensions.st_setsrid(extensions.st_makepoint(p_lon, p_lat), 4326)::extensions.geography, p_radius_m)
  order by extensions.st_distance(t.location, extensions.st_setsrid(extensions.st_makepoint(p_lon, p_lat), 4326)::extensions.geography)
  limit 500;
$$;

-- Zugriff: App liest nur (anon + angemeldet), schreiben nur mit Service-Rolle (Pipeline).
alter table public.places          enable row level security;
alter table public.stories         enable row level security;
alter table public.audio_assets    enable row level security;
alter table public.story_triggers  enable row level security;

create policy "Lesen für alle" on public.places         for select to anon, authenticated using (true);
create policy "Veröffentlichte Geschichten lesen" on public.stories for select to anon, authenticated using (status = 'published');
create policy "Lesen für alle" on public.audio_assets   for select to anon, authenticated using (true);
create policy "Lesen für alle" on public.story_triggers for select to anon, authenticated using (true);

grant execute on function public.triggers_near(double precision, double precision, double precision) to anon, authenticated;

-- Speicher für Audiodateien: öffentlich lesbar (Dateinamen sind Hashes), schreiben nur Service-Rolle.
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('audio', 'audio', true, 20971520, array['audio/mpeg'])
on conflict (id) do nothing;
