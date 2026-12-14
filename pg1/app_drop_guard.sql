-- Drop guard for appdb (Drill 4): rolls back every DROP that hits objects in
-- schema app, also for postgres. It stops accidents, not intent: one
-- transaction may opt in with
--   begin; set local homelab.allow_drop = on; drop ...; commit;
-- and a superuser can switch event triggers off (event_triggers = off).
-- Also DROP COLUMN, DROP INDEX, DROP DEFAULT and constraints (on PostgreSQL 18
-- even DROP NOT NULL) need the opt-in; pg_restore --clean needs
-- PGOPTIONS='-c homelab.allow_drop=on'. TRUNCATE is not covered.
-- Staging tables belong in their own schema, never in app.
-- Install on the leader (replicas follow):
--   sudo -u postgres psql -X -d appdb -v ON_ERROR_STOP=1 -f app_drop_guard.sql
begin;

create schema if not exists guard;
revoke all on schema guard from public;

create or replace function guard.app_drop_guard() returns event_trigger
language plpgsql
set search_path = pg_catalog
as $$
declare
  n int;
  hit text;
begin
  if current_setting('homelab.allow_drop', true) = 'on' then
    return;
  end if;
  select count(*),
         coalesce(string_agg(what, ', ') filter (where original), string_agg(what, ', '))
    into n, hit
    from (select object_type || ' ' || object_identity as what, original
            from pg_event_trigger_dropped_objects()
           where schema_name = 'app' or (object_type = 'schema' and object_name = 'app')) d;
  if n > 0 then
    raise exception 'app_drop_guard blocked the drop of %', hit
      using hint = 'Intended? begin; set local homelab.allow_drop = on; '
                   || '<the drop>; commit;';
  end if;
end;
$$;
revoke all on function guard.app_drop_guard() from public;

drop event trigger if exists app_drop_guard;
create event trigger app_drop_guard on sql_drop execute function guard.app_drop_guard();

commit;
