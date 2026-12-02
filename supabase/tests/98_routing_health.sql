-- =============================================================================
-- Warehouse-wise alert routing and automation health.
-- =============================================================================

do $$
declare v_alert uuid;
begin
  perform tests.as_postgres();
  update public.alerts set status = 'resolved', resolved_at = now() where status <> 'resolved';
  delete from public.notifications;

  -- Off (default): everyone except viewers, as before
  v_alert := private.raise_alert(tests.id('company_a'), tests.id('wh_a2'), null, null, 'sensor_offline', 'warning', 'route:1', 'Routing off', 'x', null, null, null);
  perform tests.eq($q$ select count(*) from public.notifications where title = 'Routing off' $q$,
                   (select count(*)::int from public.company_members where company_id = tests.id('company_a') and role <> 'viewer'),
                   'routing off: every non-viewer is notified');

  -- On: owner/admin always, manager only for assigned warehouse, operator only on the alert team
  update public.companies set route_alerts_by_warehouse = true where id = tests.id('company_a');
  v_alert := private.raise_alert(tests.id('company_a'), tests.id('wh_a2'), null, null, 'sensor_offline', 'warning', 'route:2', 'Second warehouse', 'x', null, null, null);
  perform tests.eq($q$ select count(*) from public.notifications where title = 'Second warehouse' and user_id in ('a0000000-0000-4000-8000-000000000003', 'a0000000-0000-4000-8000-000000000004') $q$, 0,
                   'manager and operator of another warehouse are not notified');
  perform tests.eq($q$ select count(*) from public.notifications where title = 'Second warehouse' and user_id in ('a0000000-0000-4000-8000-000000000001', 'a0000000-0000-4000-8000-000000000002') $q$, 2,
                   'owner and admin still see every warehouse');
  v_alert := private.raise_alert(tests.id('company_a'), tests.id('wh_a1'), null, null, 'sensor_offline', 'warning', 'route:3', 'First warehouse', 'x', null, null, null);
  perform tests.eq($q$ select count(*) from public.notifications where title = 'First warehouse' and user_id = 'a0000000-0000-4000-8000-000000000003' $q$, 1, 'assigned manager is notified');
  perform tests.eq($q$ select count(*) from public.notifications where title = 'First warehouse' and user_id = 'a0000000-0000-4000-8000-000000000004' $q$, 0, 'operator not on the team is not');

  -- Alert team, managed by owners/admins only
  perform tests.as_user('a0000000-0000-4000-8000-000000000003');
  perform tests.throws(format($q$ insert into public.warehouse_alert_recipients (company_id, warehouse_id, user_id) values (%L, %L, 'a0000000-0000-4000-8000-000000000004') $q$,
                       tests.id('company_a'), tests.id('wh_a1')), 'managers cannot change alert teams', 'row-level security');
  perform tests.as_user('a0000000-0000-4000-8000-000000000002');
  insert into public.warehouse_alert_recipients (company_id, warehouse_id, user_id) values (tests.id('company_a'), tests.id('wh_a1'), 'a0000000-0000-4000-8000-000000000004');
  perform tests.throws(format($q$ insert into public.warehouse_alert_recipients (company_id, warehouse_id, user_id) values (%L, %L, 'a0000000-0000-4000-8000-000000000005') $q$,
                       tests.id('company_a'), tests.id('wh_a1')), 'viewers cannot join an alert team', 'Viewers cannot receive alerts');
  perform tests.as_user('b0000000-0000-4000-8000-000000000001');
  perform tests.eq('select count(*) from public.warehouse_alert_recipients', 0, 'other companies cannot see alert teams');

  perform tests.as_postgres();
  v_alert := private.raise_alert(tests.id('company_a'), tests.id('wh_a1'), null, null, 'sensor_offline', 'warning', 'route:4', 'Team member', 'x', null, null, null);
  perform tests.eq($q$ select count(*) from public.notifications where title = 'Team member' and user_id = 'a0000000-0000-4000-8000-000000000004' $q$, 1, 'operator on the alert team is notified');

  -- Escalation level 2 follows routing; warehouse overrides the company time
  update public.alerts set status = 'resolved', resolved_at = now() where status <> 'resolved';
  delete from public.notifications;
  update public.warehouses set escalation_minutes = 5, escalation_level2_minutes = 10 where id = tests.id('wh_a2');
  insert into public.alerts (company_id, warehouse_id, type, severity, dedupe_key, title, opened_at)
  values (tests.id('company_a'), tests.id('wh_a2'), 'sensor_offline', 'warning', 'route:esc', 'Escalate here', now() - interval '12 minutes');
  perform private.sweep_escalations();
  perform tests.eq($q$ select count(*) from public.alerts where dedupe_key = 'route:esc' and escalation_level = 2 $q$, 1, 'warehouse escalation times apply (company default is 15/60)');
  perform tests.eq($q$ select count(*) from public.notifications where title like 'Still not acknowledged: Escalate here' and user_id in ('a0000000-0000-4000-8000-000000000003', 'a0000000-0000-4000-8000-000000000004') $q$, 0,
                   'level 2 goes only to the warehouse team');
  update public.companies set route_alerts_by_warehouse = false where id = tests.id('company_a');
  update public.warehouses set escalation_minutes = null, escalation_level2_minutes = null where id = tests.id('wh_a2');

  -- Health
  delete from public.automation_runs;
  delete from public.automation_health_events;
  perform tests.eq($q$ select count(*) from jsonb_array_elements(public.automation_health()) c where c ->> 'check' = 'scheduler' and not (c ->> 'ok')::boolean $q$, 1, 'no runs: scheduler is reported as not running');
  perform tests.as_service();
  perform public.record_automation_health();
  perform tests.as_postgres();
  perform tests.eq($q$ select count(*) from public.automation_health_events where check_name = 'scheduler' and status = 'failing' $q$, 1, 'the failure is recorded once');
  perform tests.as_service();
  perform public.record_automation_health();
  perform tests.as_postgres();
  perform tests.eq($q$ select count(*) from public.automation_health_events where check_name = 'scheduler' $q$, 1, 'not recorded twice');
  insert into public.automation_runs (job, started_at, finished_at, status) values ('sweeps', now() - interval '3 minutes', now() - interval '3 minutes', 'error'),
    ('sweeps', now() - interval '2 minutes', now() - interval '2 minutes', 'error'), ('sweeps', now() - interval '1 minute', now() - interval '1 minute', 'error');
  perform tests.as_service();
  perform public.record_automation_health();
  perform tests.as_postgres();
  perform tests.eq($q$ select count(*) from public.automation_health_events where check_name = 'scheduler' and status = 'recovered' $q$, 1, 'recovery is recorded');
  perform tests.eq($q$ select count(*) from public.automation_health_events where check_name = 'job_failures' and status = 'failing' $q$, 1, 'three failed runs in a row are flagged');

  perform tests.as_user('a0000000-0000-4000-8000-000000000001');
  perform tests.throws('select public.automation_health_for_admin()', 'company owners cannot read platform health', 'Not allowed');
  perform tests.eq('select count(*) from public.automation_health_events', 0, 'nor its history');
  perform tests.as_user('d0000000-0000-4000-8000-000000000001');
  perform tests.eq('select jsonb_array_length(public.automation_health_for_admin())', 6, 'super admins can');

  perform tests.as_service();
  perform tests.eq($q$ select (public.run_sweeps() ? 'health')::int $q$, 1, 'health runs every 5 minutes');
end $$;

\echo 'All routing and health tests passed.'
