-- Read-only manifest of Companion-owned objects in public.
-- Run with psql -X -q -t -A -v ON_ERROR_STOP=1 -f extract_schema_manifest.sql > manifest.json
-- Same SQL must be used against PROD audit and isolated local DB.
WITH
selected_tables AS (
 SELECT c.oid, c.relname, c.relrowsecurity, c.relforcerowsecurity
 FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace
 WHERE n.nspname='public' AND c.relkind IN ('r','p')
 AND c.relname IN ('games','game_players','player_pokemon','pokemon_catalog','player_encounters','player_wild_combats','encounter_lookup','starter_choices')
),
columns AS (
 SELECT t.relname AS parent, a.attnum AS position, a.attname AS name,
 format_type(a.atttypid,a.atttypmod) AS data_type, a.attnotnull AS not_null,
 pg_get_expr(d.adbin,d.adrelid) AS default_expr,
 a.attidentity AS identity_kind, a.attgenerated AS generated_kind
 FROM selected_tables t JOIN pg_attribute a ON a.attrelid=t.oid
 LEFT JOIN pg_attrdef d ON d.adrelid=t.oid AND d.adnum=a.attnum
 WHERE a.attnum>0 AND NOT a.attisdropped
),
constraints AS (
 SELECT t.relname AS parent, x.conname AS name, x.contype AS kind,
 pg_get_constraintdef(x.oid,true) AS definition
 FROM selected_tables t JOIN pg_constraint x ON x.conrelid=t.oid
),
indexes AS (
 SELECT t.relname AS parent, i.relname AS name, pg_get_indexdef(i.oid) AS definition
 FROM selected_tables t JOIN pg_index ix ON ix.indrelid=t.oid
 JOIN pg_class i ON i.oid=ix.indexrelid
),
policies AS (
 SELECT t.relname AS parent, p.polname AS name, p.polcmd AS command,
 p.polpermissive AS permissive,
 (SELECT array_agg(r.rolname ORDER BY r.rolname) FROM pg_roles r WHERE r.oid=ANY(p.polroles)) AS roles,
 pg_get_expr(p.polqual,p.polrelid) AS using_expr,
 pg_get_expr(p.polwithcheck,p.polrelid) AS check_expr
 FROM selected_tables t JOIN pg_policy p ON p.polrelid=t.oid
),
functions AS (
 SELECT p.proname AS name, pg_get_function_identity_arguments(p.oid) AS arguments,
 pg_get_function_result(p.oid) AS returns,
 pg_get_functiondef(p.oid) AS definition,
 p.prosecdef AS security_definer,
 p.provolatile AS volatility,
 p.proconfig AS config
 FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
 WHERE n.nspname='public' AND p.proname IN
 ('add_my_pokemon','change_my_pokemon_hp','choose_my_starter','create_game',
 'is_game_member','join_game','my_wild_combat_action','prevent_wild_combat_replay',
 'roll_my_encounter','update_my_trainer')
),
triggers AS (
 SELECT t.relname AS parent, tr.tgname AS name,
 pg_get_triggerdef(tr.oid,true) AS definition
 FROM selected_tables t JOIN pg_trigger tr ON tr.tgrelid=t.oid
 WHERE NOT tr.tgisinternal
)
SELECT jsonb_pretty(jsonb_build_object(
 'format_version',1,
 'tables', COALESCE((SELECT jsonb_agg(jsonb_build_object('name',relname,'rls',relrowsecurity,'force_rls',relforcerowsecurity) ORDER BY relname) FROM selected_tables),'[]'::jsonb),
 'columns', COALESCE((SELECT jsonb_agg(to_jsonb(c) ORDER BY parent,position) FROM columns c),'[]'::jsonb),
 'constraints', COALESCE((SELECT jsonb_agg(to_jsonb(c) ORDER BY parent,name) FROM constraints c),'[]'::jsonb),
 'indexes', COALESCE((SELECT jsonb_agg(to_jsonb(i) ORDER BY parent,name) FROM indexes i),'[]'::jsonb),
 'policies', COALESCE((SELECT jsonb_agg(to_jsonb(p) ORDER BY parent,name) FROM policies p),'[]'::jsonb),
 'functions', COALESCE((SELECT jsonb_agg(to_jsonb(f) ORDER BY name,arguments) FROM functions f),'[]'::jsonb),
 'triggers', COALESCE((SELECT jsonb_agg(to_jsonb(t) ORDER BY parent,name) FROM triggers t),'[]'::jsonb)
));
