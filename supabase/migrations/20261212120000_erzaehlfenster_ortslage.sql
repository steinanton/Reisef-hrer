-- Erzählfenster (12.12.2026, Antons Freigabe): Die App braucht neben dem Erzählbereich (Punkt + Radius)
-- auch die echte Lage des Ortes, damit „rechts/links“ stimmt und der Fahrplan die Nähe zum Ort werten kann.
-- 1) triggers_near liefert zusätzlich place_lat/place_lon (aus places.location).
-- 2) Die handgeschriebenen Reihen Drittes Reich (A8) und A95 bekommen ihre echte Ortslage.
--    Ihr Erzählbereich bleibt an der Autobahn, damit die Reihe dort erzählt wird, wo sie hingehört.
--    Koordinaten: aus Claudes Ortskenntnis, auf einige hundert Meter genau, nicht vor Ort geprüft.
--    Geschichten über die Autobahn selbst (Arbeitsschlacht, Chiemsee-Bagger, schmale Autobahn, Walserberg,
--    Saalachbrücke, Loisachbrücke) behalten ihren Punkt.

drop function if exists public.triggers_near(double precision, double precision, double precision);
create function public.triggers_near(p_lat double precision, p_lon double precision, p_radius_m double precision default 60000)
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
  duration_s            numeric,
  place_lat             double precision,
  place_lon             double precision
)
language sql
stable
security invoker
set search_path = public, extensions
as $$
  select t.id, s.id, s.slug, s.title, p.name, s.tags,
         extensions.st_y(t.location::extensions.geometry), extensions.st_x(t.location::extensions.geometry),
         t.radius_m, t.bearing_deg, t.bearing_tolerance_deg, t.route_km,
         a.hash, a.storage_path, a.duration_s,
         extensions.st_y(p.location::extensions.geometry), extensions.st_x(p.location::extensions.geometry)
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

update public.places p
   set location = extensions.st_setsrid(extensions.st_makepoint(v.lon, v.lat), 4326)::extensions.geography
  from (values
    ('wp-a8-ns-stadelheim-roehm',          48.1063, 11.5944),
    ('wp-a8-ns-weisse-rose',               48.0985, 11.5960),
    ('wp-a8-ns-ramersdorf',                48.1095, 11.6200),
    ('wp-a8-ns-neubiberg-luftsport',       48.0733, 11.6383),
    ('wp-a8-ns-aibling-gefangenenlager',   47.8708, 12.0096),
    ('wp-a8-ns-aibling-kinderdorf',        47.8708, 12.0096),
    ('wp-a8-ns-goering-rosenheim',         47.8561, 12.1289),
    ('wp-a8-ns-rosenheim-bahnhof',         47.8503, 12.1192),
    ('wp-a8-ns-hohe-schule',               47.8880, 12.5330),
    ('wp-a8-ns-ratzinger',                 47.8686, 12.6431),
    ('wp-a8-ns-herr-wolf',                 47.6317, 13.0414),
    ('wp-a8-ns-sperrgebiet',               47.6317, 13.0414),
    ('wp-a8-ns-schuschnigg',               47.6328, 13.0420),
    ('wp-a8-ns-chamberlain',               47.6328, 13.0420),
    ('wp-a8-ns-kehlsteinhaus',             47.6082, 13.0418),
    ('wp-a8-ns-kleine-reichskanzlei',      47.6425, 12.9860),
    ('wp-a8-ns-fuenfundzwanzigster-april', 47.6317, 13.0414),
    ('wp-a8-ns-sprengung-obersalzberg',    47.6317, 13.0414),
    ('wp-a8-ns-gebirgsjaeger',             47.7370, 12.8810),
    ('wp-a8-ns-kugelbach',                 47.7140, 12.8550),
    ('wp-a8-ns-ainring',                   47.7990, 12.9620),
    ('wp-a8-ns-lepperdinger',              47.8163, 12.9984),
    ('wp-a8-ns-klessheim',                 47.8186, 13.0004),
    ('wp-a8-ns-maxglan-tiefland',          47.7970, 13.0120),
    ('wp-a8-ns-salzburg-dom',              47.7980, 13.0466),
    ('wp-a8-ns-buecherverbrennung',        47.7987, 13.0469),
    ('wp-a8-ns-zweig-kapuzinerberg',       47.8030, 13.0500),
    ('wp-a8-ns-leopoldskron',              47.7896, 13.0395),
    ('wp-a8-ns-villa-trapp',               47.7890, 13.0770),
    ('wp-a8-ns-glasenbach',                47.7770, 13.0670),
    ('wp-a95-ludwig-berg',                 47.9660, 11.3560),
    ('wp-a95-foehrenwald',                 47.8890, 11.4450),
    ('wp-a95-murnau-muenter',              47.6862, 11.1955),
    ('wp-a95-zugspitze',                   47.4211, 10.9853),
    ('wp-a95-werdenfels-hexen',            47.5157, 11.1138)
  ) as v(slug, lat, lon)
 where p.slug = v.slug;
