-- Ferne, bedeutende Orte (Antons Freigabe 12.12.2026): drei Stufen statt eines Radius.
--   ort         nur nah (bis 3 km)
--   region      in der Gegend (bis 10 km)
--   wahrzeichen überregional bekannt, auch ohne Sicht bis 30 km
-- Bündel: mehrere Geschichten zum selben Wahrzeichen (Obersalzberg) erzählt die App höchstens zwei je Fahrt,
-- in der Reihenfolge bundle_order.

alter table public.stories
  add column if not exists significance text check (significance in ('ort', 'region', 'wahrzeichen')),
  add column if not exists bundle text,
  add column if not exists bundle_order int;

drop function if exists public.triggers_near(double precision, double precision, double precision);
create function public.triggers_near(p_lat double precision, p_lon double precision, p_radius_m double precision default 60000)
returns table (
  trigger_id uuid, story_id uuid, story_slug text, title text, place_name text, tags text[],
  lat double precision, lon double precision, radius_m int, bearing_deg int, bearing_tolerance_deg int,
  route_km numeric, audio_hash text, audio_path text, duration_s numeric,
  place_lat double precision, place_lon double precision,
  significance text, bundle text, bundle_order int
)
language sql stable security invoker set search_path = public, extensions
as $$
  select t.id, s.id, s.slug, s.title, p.name, s.tags,
         extensions.st_y(t.location::extensions.geometry), extensions.st_x(t.location::extensions.geometry),
         t.radius_m, t.bearing_deg, t.bearing_tolerance_deg, t.route_km,
         a.hash, a.storage_path, a.duration_s,
         extensions.st_y(p.location::extensions.geometry), extensions.st_x(p.location::extensions.geometry),
         s.significance, s.bundle, s.bundle_order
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
grant execute on function public.triggers_near(double precision, double precision, double precision) to anon, authenticated;

-- Stufen der handgeschriebenen Reihen.
update public.stories s set significance = v.sig, bundle = v.bundle, bundle_order = v.ord
  from (values
    ('a8-ns-herr-wolf',                 'wahrzeichen', 'obersalzberg', 1),
    ('a8-ns-sperrgebiet',               'wahrzeichen', 'obersalzberg', 2),
    ('a8-ns-schuschnigg',               'wahrzeichen', 'obersalzberg', 3),
    ('a8-ns-chamberlain',               'wahrzeichen', 'obersalzberg', 4),
    ('a8-ns-kehlsteinhaus',             'wahrzeichen', 'obersalzberg', 5),
    ('a8-ns-fuenfundzwanzigster-april', 'wahrzeichen', 'obersalzberg', 6),
    ('a8-ns-sprengung-obersalzberg',    'wahrzeichen', 'obersalzberg', 7),
    ('a95-zugspitze',                   'wahrzeichen', null, null),
    -- Geschichten über die Autobahn selbst: bleiben an ihrem Punkt.
    ('a8-ns-arbeitsschlacht',           'ort', null, null),
    ('a8-ns-chiemsee-bagger',           'ort', null, null),
    ('a8-ns-schmale-autobahn',          'ort', null, null),
    ('a8-ns-walserberg',                'ort', null, null),
    ('a8-ns-wettlauf-berchtesgaden',    'ort', null, null),
    ('a95-autobahn',                    'ort', null, null)
  ) as v(slug, sig, bundle, ord)
 where s.slug = 'wp-' || v.slug or s.slug = v.slug;

update public.stories set significance = 'region'
 where significance is null and (slug like 'wp-a8-ns-%' or slug like 'wp-a95-%' or slug like 'a8-ns-%' or slug like 'a95-%');

-- Wahrzeichen und Region: Erzählbereich an den echten Ort legen. Reichweite so, dass die Autobahn
-- (alter Punkt) sicher drin liegt: Region höchstens 10 km, Wahrzeichen 30 km.
update public.story_triggers t
   set radius_m = case when s.significance = 'wahrzeichen' then 30000
                       else least(10000, greatest(t.radius_m, extensions.st_distance(t.location, p.location)::int + 1500)) end,
       location = p.location
  from public.stories s join public.places p on p.id = s.place_id
 where t.story_id = s.id and t.bearing_deg is null
   and s.significance in ('region', 'wahrzeichen')
   and (s.slug like 'wp-a8-ns-%' or s.slug like 'wp-a95-%');
