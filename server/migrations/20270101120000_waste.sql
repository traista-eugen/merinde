-- Food waste (#34): finding what was thrown away. The rest is in internal/api/waste.go.
create index pantry_event_thrown_away_idx on public.pantry_event (household_id, occurred_at) where reason = 'thrown_away';
