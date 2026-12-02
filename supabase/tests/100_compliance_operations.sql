-- =============================================================================
-- Incident classification, ownership, assignment, escalation;
-- maintenance performance; monthly compliance report.
-- =============================================================================

do $$
declare v_inc uuid; v_inc2 uuid; v_eq uuid; n int;
begin
  perform tests.as_postgres();
  delete from public.notification_deliveries;
  delete from public.notifications;

  -- Warehouse owner of incidents; viewers cannot be owners or assignees
  perform tests.as_user('a0000000-0000-4000-8000-000000000001');
  update public.warehouses set incident_owner = 'a0000000-0000-4000-8000-000000000003' where id = tests.id('wh_a1');
  perform tests.as_user('a0000000-0000-4000-8000-000000000004');  -- operator reports
  insert into public.incidents (company_id, warehouse_id, title, severity, category)
  values (tests.id('company_a'), tests.id('wh_a1'), 'Pallet left outside the cold room', 'warning', 'handling_error') returning id into v_inc;
  perform tests.as_postgres();
  perform tests.eq(format($q$ select count(*) from public.incidents where id = %L and assigned_to = 'a0000000-0000-4000-8000-000000000003' and assigned_at is not null $q$, v_inc), 1,
                   'new incidents go to the warehouse''s incident owner');
  perform tests.eq(format($q$ select count(*) from public.notifications where user_id = 'a0000000-0000-4000-8000-000000000003' and type = 'incident.assigned' and link = '/app/incidents/%s' $q$, v_inc), 1,
                   'the assignee is told');
  perform tests.eq($q$ select least(count(*), 1) from public.notification_deliveries where channel = 'email' and subject like 'Incident assigned to you:%' $q$, 1, 'and e-mailed');

  perform tests.as_user('a0000000-0000-4000-8000-000000000004');
  perform tests.throws(format($q$ update public.incidents set assigned_to = 'a0000000-0000-4000-8000-000000000005' where id = %L $q$, v_inc), 'viewers cannot be assigned', 'Viewers cannot be assigned');
  perform tests.throws(format($q$ update public.incidents set category = 'aliens' where id = %L $q$, v_inc), 'unknown categories are refused', 'check');
  update public.incidents set assigned_to = 'a0000000-0000-4000-8000-000000000004', root_cause_category = 'people' where id = v_inc;
  perform tests.as_postgres();
  perform tests.eq($q$ select count(*) from public.notifications where user_id = 'a0000000-0000-4000-8000-000000000004' and type = 'incident.assigned' $q$, 0,
                   'no notice when you assign yourself');

  -- Escalation: open with no update for the set hours
  update public.companies set incident_escalation_hours = 2 where id = tests.id('company_a');
  perform private.sweep_incident_escalations();
  perform tests.eq(format($q$ select count(*) from public.notifications where type = 'incident.escalated' and link = '/app/incidents/%s' $q$, v_inc), 0, 'recent activity: no escalation');
  update public.incidents set updated_at = now() - interval '3 hours', created_at = now() - interval '3 hours' where id = v_inc;
  update public.incident_updates set created_at = now() - interval '3 hours' where incident_id = v_inc;
  alter table public.incidents disable trigger incidents_set_updated_at;
  update public.incidents set updated_at = now() - interval '3 hours' where id = v_inc;
  alter table public.incidents enable trigger incidents_set_updated_at;
  perform private.sweep_incident_escalations();
  perform private.sweep_incident_escalations();
  perform tests.eq(format($q$ select count(*) from public.notifications where type = 'incident.escalated' and link = '/app/incidents/%s' $q$, v_inc),
                   (select count(*)::int from public.company_members where company_id = tests.id('company_a') and role in ('owner', 'admin')),
                   'owners and admins are told once');
  perform tests.eq($q$ select least(count(*), 1) from public.notification_deliveries where subject like '[Incident needs attention] No update for 2 hours:%' $q$, 1, 'escalation e-mail queued');
  perform tests.as_user('a0000000-0000-4000-8000-000000000004');
  insert into public.incident_updates (company_id, incident_id, body) values (tests.id('company_a'), v_inc, 'Moved back inside, probe check done.');
  perform tests.as_postgres();
  perform tests.eq(format($q$ select count(*) from public.incidents where id = %L and escalated_at is null $q$, v_inc), 1, 'an update clears the escalation');
  update public.companies set incident_escalation_hours = 0 where id = tests.id('company_a');
  alter table public.incidents disable trigger incidents_set_updated_at;
  update public.incidents set updated_at = now() - interval '9 hours' where id = v_inc;
  alter table public.incidents enable trigger incidents_set_updated_at;
  update public.incident_updates set created_at = now() - interval '9 hours' where incident_id = v_inc;
  perform tests.eq('select private.sweep_incident_escalations()', 0, '0 switches escalation off');

  -- Maintenance performance
  insert into public.equipment (company_id, warehouse_id, name, category)
  values (tests.id('company_a'), tests.id('wh_a1'), 'Perf compressor', 'compressor') returning id into v_eq;
  insert into public.maintenance_tasks (company_id, warehouse_id, equipment_id, title, due_at, status, completed_at, notes) values
    (tests.id('company_a'), tests.id('wh_a1'), v_eq, 'On time task', now() - interval '10 days', 'completed', now() - interval '11 days', 'ok'),
    (tests.id('company_a'), tests.id('wh_a1'), v_eq, 'Late task', now() - interval '10 days', 'completed', now() - interval '9 days', 'ok'),
    (tests.id('company_a'), tests.id('wh_a1'), v_eq, 'Missed task', now() - interval '5 days', 'pending', null, null),
    (tests.id('company_a'), tests.id('wh_a1'), v_eq, 'Cancelled task', now() - interval '5 days', 'cancelled', null, null),
    (tests.id('company_a'), tests.id('wh_a1'), v_eq, 'Future task', now() + interval '5 days', 'pending', null, null);
  perform tests.as_user('a0000000-0000-4000-8000-000000000005');
  perform tests.eq(format($q$ select count(*) from public.maintenance_performance(now() - interval '30 days', now() + interval '30 days')
                             where equipment_id = %L and due = 3 and completed = 2 and on_time = 1 and late = 1 and still_open = 1
                               and completion_pct = 66.7 and on_time_pct = 50.0 and avg_delay_hours = 24.0 $q$, v_eq), 1,
                   'completion and on-time rates per equipment (cancelled and future tasks left out)');
  perform tests.as_user('b0000000-0000-4000-8000-000000000001');
  perform tests.eq($q$ select count(*) from public.maintenance_performance(now() - interval '30 days', now()) $q$, 0, 'other companies see nothing');

  -- Monthly compliance report
  perform tests.as_postgres();
  update public.companies set monthly_report_sent_on = null where id = tests.id('company_a');
  perform private.sweep_monthly_reports(true);
  perform tests.eq($q$ select count(*) from public.notifications where company_id = tests.id('company_a') and type = 'report.monthly'
                      and body like '%Readings within limits:%' and body like '%Maintenance:%' and body like '%Simulated readings are not counted%' $q$,
                   (select count(*)::int from public.company_members where company_id = tests.id('company_a') and role in ('owner', 'admin', 'warehouse_manager')),
                   'monthly report goes to owners, admins and managers');
  perform tests.eq($q$ select least(count(*), 1) from public.notification_deliveries where channel = 'email' and subject like 'Monthly compliance report:%' $q$, 1, 'and is e-mailed');
  perform tests.eq('select private.sweep_monthly_reports(true)', 0, 'once a month');
  update public.profiles set monthly_report = false where id = 'a0000000-0000-4000-8000-000000000003';
  update public.companies set monthly_report_sent_on = null where id = tests.id('company_a');
  delete from public.notification_deliveries;
  perform private.sweep_monthly_reports(true);
  perform tests.eq($q$ select count(*) from public.notification_deliveries where subject like 'Monthly compliance report:%' and recipient = 'manager.a@example.com' $q$, 0,
                   'people can switch the e-mail off for themselves');

  perform tests.as_service();
  perform tests.eq($q$ select (public.run_sweeps() ?& array['monthly_reports', 'incident_escalations'])::int $q$, 1, 'both run every 5 minutes');
end $$;

\echo 'All compliance and operations tests passed.'
