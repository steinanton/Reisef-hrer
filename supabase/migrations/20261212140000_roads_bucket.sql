-- Öffentlicher Speicher für Straßennetz-Kacheln (Routenvorschau). Schreiben nur die Edge Function „roads“ (Service-Rolle).
insert into storage.buckets (id, name, public) values ('roads', 'roads', true) on conflict (id) do nothing;
