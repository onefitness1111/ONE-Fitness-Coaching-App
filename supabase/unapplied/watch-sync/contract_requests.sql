-- Runs the exact column lists and RPC names both clients generate.
\set ON_ERROR_STOP on

-- Unmigrated: legacy columns exist, watch-only columns do not, capability is absent.
do $$
begin
  begin
    perform exercise_name, set_num, reps, weight, reps_at, weight_at, ended_at, attempt_id
      from public.live_set_logs limit 0;
  exception when others then
    raise exception 'legacy live select failed: %', sqlerrm;
  end;
  begin
    perform time_text from public.live_set_logs limit 0;
    raise exception 'unmigrated live_set_logs unexpectedly has time_text';
  exception when undefined_column then
    null;
  end;
  if to_regprocedure('public.watch_sync_capability()') is not null then
    raise exception 'capability existed before migration';
  end if;
end $$;

\i apply.sql

-- Migrated: the watch and phone selects and RPCs succeed.
do $$
begin
  perform exercise_name, set_num, reps, weight, reps_at, weight_at, ended_at, attempt_id
    from public.live_set_logs limit 0;
  perform exercise_name, set_num, reps, weight, reps_at, weight_at, ended_at, attempt_id,
          time_text, time_at, distance_text, distance_at, revision,
          reps_cleared, weight_cleared, time_cleared, distance_cleared
    from public.watch_live_sets limit 0;
  if public.watch_sync_capability() is not true then
    raise exception 'capability did not return true after migration';
  end if;
end $$;

select 'contract requests passed' as result;
