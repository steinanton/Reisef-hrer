-- App-Funktionen: Daumen hoch/runter je Geschichte.
-- Die App schreibt nur über submit_feedback(); lesen kann sie die Stimmen nicht (Auswertung nur mit Service-Rolle).

create table if not exists public.story_feedback (
  story_id    uuid not null references public.stories(id) on delete cascade,
  device_id   uuid not null,                      -- zufällige Kennung pro App-Installation, kein Personenbezug
  vote        smallint not null check (vote in (-1, 1)),
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now(),
  primary key (story_id, device_id)
);
alter table public.story_feedback enable row level security;
grant all on public.story_feedback to service_role;

create or replace function public.submit_feedback(p_story_id uuid, p_device_id uuid, p_vote int)
returns void
language sql volatile security definer set search_path = public as $$
  insert into public.story_feedback (story_id, device_id, vote)
  values (p_story_id, p_device_id, p_vote::smallint)
  on conflict (story_id, device_id) do update set vote = excluded.vote, updated_at = now();
$$;
revoke all on function public.submit_feedback(uuid, uuid, int) from public;
grant execute on function public.submit_feedback(uuid, uuid, int) to anon, authenticated, service_role;

-- Übersicht für die Pipeline/Auswertung: Stimmen je Geschichte.
create or replace view public.story_feedback_summary with (security_invoker = true) as
  select s.id as story_id, s.title, s.tags,
         count(*) filter (where f.vote = 1)  as up,
         count(*) filter (where f.vote = -1) as down
  from public.stories s left join public.story_feedback f on f.story_id = s.id
  group by s.id;
revoke all on public.story_feedback_summary from anon, authenticated;
grant select on public.story_feedback_summary to service_role;
