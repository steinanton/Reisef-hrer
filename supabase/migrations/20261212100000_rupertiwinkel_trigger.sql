-- „Mistgabeln und Sensen“ (a8-rupertiwinkel) löste erst in Salzburg-Maxglan aus (alter Punkt 47.79579/13.00127 lag
-- auf der B1, ca. 4 km hinter der Grenze). Neuer Punkt per OSRM auf die A8 Richtung Salzburg gesnappt,
-- 11 km vor der Grenze (zwischen Inzell- und Mozartkugel-Punkt); Text beginnt mit „Du bist noch in Bayern“.
update public.story_triggers t
   set location = extensions.st_setsrid(extensions.st_makepoint(12.82976, 47.81779), 4326)::extensions.geography,
       bearing_deg = 149
  from public.stories s
 where s.id = t.story_id and s.slug = 'a8-rupertiwinkel';
