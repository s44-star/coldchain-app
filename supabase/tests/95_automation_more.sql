-- =============================================================================
-- Trend warnings, two-level escalation, automatic incidents, maintenance
-- reminders, weekly summary and the automation log.
-- =============================================================================

do $$
declare
  v_zone uuid; v_sensor uuid; v_zone2 uuid; v_sensor2 uuid; v jsonb; v_alert uuid; v_task uuid;
  t timestamptz := now();
begin
  perform tests.as_postgres();
  update public.alerts set status = 'resolved', resolved_at = now() where status <> 'resolved';
  insert into public.storage_zones (company_id, warehouse_id, name, type, min_temp_c, max_temp_c)
  values (tests.id('company_a'), tests.id('wh_a1'), 'Trend chiller', 'refrigerated', 2, 8) returning id into v_zone;
  insert into public.sensors (company_id, warehouse_id, zone_id, name, external_device_id)
  values (tests.id('company_a'), tests.id('wh_a1'), v_zone, 'Trend probe', 'dev-trend') returning id into v_sensor;
  insert into public.storage_zones (company_id, warehouse_id, name, type, min_temp_c, max_temp_c)
  values (tests.id('company_a'), tests.id('wh_a1'), 'Reversing chiller', 'refrigerated', 2, 8) returning id into v_zone2;
  insert into public.sensors (company_id, warehouse_id, zone_id, name, external_device_id)
  values (tests.id('company_a'), tests.id('wh_a1'), v_zone2, 'Reversing probe', 'dev-rev') returning id into v_sensor2;

  -- Steady climb towards 8 °C
  perform tests.as_service();
  v := public.ingest_readings(v_sensor, jsonb_build_array(jsonb_build_object('recorded_at', t - interval '50 minutes', 'temperature_c', 4.0)));
  v := public.ingest_readings(v_sensor, jsonb_build_array(jsonb_build_object('recorded_at', t - interval '40 minutes', 'temperature_c', 4.8)));
  v := public.ingest_readings(v_sensor, jsonb_build_array(jsonb_build_object('recorded_at', t - interval '30 minutes', 'temperature_c', 5.6)));
  perform tests.eq(format($q$ select count(*) from public.alerts where zone_id = %L and type = 'trend_warning' $q$, v_zone), 0, 'three readings are not enough for a trend');
  v := public.ingest_readings(v_sensor, jsonb_build_array(jsonb_build_object('recorded_at', t - interval '20 minutes', 'temperature_c', 6.4)));
  perform tests.eq(format($q$ select count(*) from public.alerts where zone_id = %L and type = 'trend_warning' and status = 'open'
                            and title = 'Trend chiller heading above 8 °C' and message like 'Rose 2.4 °C in the last 30 minutes%%' $q$, v_zone), 1,
                   'a steady climb raises an early warning before the limit');
  perform tests.eq(format($q$ select count(*) from public.alerts where zone_id = %L and type = 'temperature_high' $q$, v_zone), 0, 'no limit alert yet');
  v := public.ingest_readings(v_sensor, jsonb_build_array(jsonb_build_object('recorded_at', t - interval '5 minutes', 'temperature_c', 9.1)));
  perform tests.eq(format($q$ select count(*) from public.alerts where zone_id = %L and type = 'temperature_high' and status = 'open' $q$, v_zone), 1, 'crossing the limit raises the normal alert');
  perform tests.eq(format($q$ select count(*) from public.alerts where zone_id = %L and type = 'trend_warning' and status = 'resolved'
                            and resolution_notes like 'Resolved automatically: the limit was crossed%%' and resolved_by is null $q$, v_zone), 1,
                   'the early warning closes itself when the limit alert takes over');

  -- Climb, then recovery
  v := public.ingest_readings(v_sensor2, jsonb_build_array(jsonb_build_object('recorded_at', t - interval '55 minutes', 'temperature_c', 4.0)));
  v := public.ingest_readings(v_sensor2, jsonb_build_array(jsonb_build_object('recorded_at', t - interval '50 minutes', 'temperature_c', 4.8)));
  v := public.ingest_readings(v_sensor2, jsonb_build_array(jsonb_build_object('recorded_at', t - interval '45 minutes', 'temperature_c', 5.6)));
  v := public.ingest_readings(v_sensor2, jsonb_build_array(jsonb_build_object('recorded_at', t - interval '35 minutes', 'temperature_c', 6.4)));
  perform tests.eq(format($q$ select count(*) from public.alerts where zone_id = %L and type = 'trend_warning' and status = 'open' $q$, v_zone2), 1, 'second zone warns too');
  v := public.ingest_readings(v_sensor2, jsonb_build_array(jsonb_build_object('recorded_at', t - interval '25 minutes', 'temperature_c', 4.0)));
  v := public.ingest_readings(v_sensor2, jsonb_build_array(jsonb_build_object('recorded_at', t - interval '15 minutes', 'temperature_c', 3.0)));
  v := public.ingest_readings(v_sensor2, jsonb_build_array(jsonb_build_object('recorded_at', t - interval '5 minutes', 'temperature_c', 2.8)));
  perform tests.eq(format($q$ select count(*) from public.alerts where zone_id = %L and type = 'trend_warning' and status = 'resolved'
                            and resolution_notes = 'Resolved automatically: the trend reversed.' $q$, v_zone2), 1,
                   'the early warning closes itself when the trend reverses');

  -- Trend warnings can be switched off
  perform tests.as_postgres();
  update public.companies set trend_warnings = false where id = tests.id('company_a');
  update public.alerts set status = 'resolved' where zone_id = v_zone2 and status <> 'resolved';
  perform tests.as_service();
  v := public.ingest_readings(v_sensor2, jsonb_build_array(jsonb_build_object('recorded_at', t - interval '2 minutes', 'temperature_c', 7.5)));
  v := public.ingest_readings(v_sensor2, jsonb_build_array(jsonb_build_object('recorded_at', t - interval '1 minute', 'temperature_c', 7.9)));
  perform tests.eq(format($q$ select count(*) from public.alerts where zone_id = %L and type = 'trend_warning' and status <> 'resolved' $q$, v_zone2), 0, 'trend warnings can be switched off');
  perform tests.as_postgres();
  update public.companies set trend_warnings = true where id = tests.id('company_a');

  -- Two-level escalation
  update public.alerts set status = 'resolved', resolved_at = now() where status <> 'resolved';
  delete from public.notifications;
  update public.companies set escalation_minutes = 15, escalation_level2_minutes = 60 where id = tests.id('company_a');
  insert into public.alerts (company_id, warehouse_id, zone_id, type, severity, dedupe_key, title, opened_at)
  values (tests.id('company_a'), tests.id('wh_a1'), v_zone, 'temperature_high', 'warning', 'test:l1', 'Level one only', now() - interval '20 minutes');
  insert into public.alerts (company_id, warehouse_id, zone_id, type, severity, dedupe_key, title, opened_at)
  values (tests.id('company_a'), tests.id('wh_a1'), v_zone, 'temperature_high', 'warning', 'test:l2', 'Level two', now() - interval '70 minutes');
  insert into public.alerts (company_id, warehouse_id, zone_id, type, severity, dedupe_key, title, opened_at)
  values (tests.id('company_a'), tests.id('wh_a1'), v_zone, 'trend_warning', 'warning', 'test:trend', 'Trend never escalates', now() - interval '90 minutes');
  perform private.sweep_escalations();
  perform tests.eq($q$ select count(*) from public.alerts where dedupe_key = 'test:l1' and escalation_level = 1 $q$, 1, 'twenty minutes: level 1');
  perform tests.eq($q$ select count(*) from public.alerts where dedupe_key = 'test:l2' and escalation_level = 2 $q$, 1, 'seventy minutes: level 2');
  perform tests.eq($q$ select count(*) from public.alerts where dedupe_key = 'test:trend' and escalation_level = 0 $q$, 1, 'early warnings never escalate');
  perform tests.eq($q$ select count(*) from public.notifications n where n.title = 'Still not acknowledged: Level two' $q$,
                   (select count(*)::int from public.company_members where company_id = tests.id('company_a') and role <> 'viewer'),
                   'level 2 reaches everyone except viewers');
  perform tests.eq($q$ select count(*) from public.notifications n where n.title like 'Still not acknowledged: Level one%' $q$, 0, 'level 1 alerts are not sent to everyone');
  perform private.sweep_escalations();
  perform tests.eq($q$ select count(*) from public.notifications where type = 'alert.escalated' and title like 'Still not acknowledged: Level two' $q$,
                   (select count(*)::int from public.company_members where company_id = tests.id('company_a') and role <> 'viewer'),
                   'each level is sent once');

  -- Automatic incident
  update public.alerts set status = 'resolved', resolved_at = now() where status <> 'resolved';
  delete from public.notification_deliveries;
  insert into public.alerts (company_id, warehouse_id, zone_id, type, severity, dedupe_key, title, opened_at, observed_value, threshold_value)
  values (tests.id('company_a'), tests.id('wh_a1'), v_zone, 'temperature_high', 'critical', 'test:incident', 'Trend chiller above 8 °C', now() - interval '40 minutes', 11.2, 8)
  returning id into v_alert;
  insert into public.alerts (company_id, warehouse_id, zone_id, type, severity, dedupe_key, title, opened_at)
  values (tests.id('company_a'), tests.id('wh_a1'), v_zone, 'temperature_high', 'warning', 'test:noincident', 'Warning only', now() - interval '40 minutes');
  perform tests.eq('select private.sweep_auto_incidents()', 1, 'one critical alert past the window opens one incident');
  perform tests.eq(format($q$ select count(*) from public.incidents where alert_id = %L and created_automatically and severity = 'critical'
                            and title = 'Automatic: Trend chiller above 8 °C'
                            and description like 'Opened automatically because this critical alert was still unresolved after 30 minutes.%%'
                            and description like '%%Last value: 11.2 (limit 8)%%' and description like '%%Readings since the alert:%%' $q$, v_alert), 1,
                   'the incident records what happened from real data');
  perform tests.eq($q$ select least(count(*), 1) from public.notification_deliveries where channel = 'email' and subject like 'Incident opened automatically:%' $q$, 1, 'managers are e-mailed about the incident');
  perform tests.eq('select private.sweep_auto_incidents()', 0, 'never two incidents for one alert');

  -- Maintenance reminder before the due date, closed when the task is done
  insert into public.maintenance_tasks (company_id, warehouse_id, equipment_id, title, due_at)
  values (tests.id('company_a'), tests.id('wh_a1'), tests.id('equip_a1'), 'Clean condenser coil', now() + interval '1 day')
  returning id into v_task;
  perform public.sweep_maintenance();
  perform tests.eq(format($q$ select count(*) from public.alerts where dedupe_key = %L and type = 'maintenance_due' and severity = 'info' and status = 'open' $q$, 'task:' || v_task || ':due'), 1, 'reminder before the due date');
  perform public.sweep_maintenance();
  perform tests.eq(format($q$ select count(*) from public.alerts where dedupe_key = %L $q$, 'task:' || v_task || ':due'), 1, 'one reminder per task');
  update public.maintenance_tasks set status = 'completed', notes = 'Done' where id = v_task;
  perform public.sweep_maintenance();
  perform tests.eq(format($q$ select count(*) from public.alerts where dedupe_key = %L and status = 'resolved' and resolution_notes = 'Resolved automatically: the maintenance task was completed.' $q$, 'task:' || v_task || ':due'), 1, 'reminder resolves itself once the task is done');

  -- Weekly summary
  delete from public.notifications where type = 'report.weekly';
  update public.companies set weekly_summary_sent_on = null where id = tests.id('company_a');
  perform private.sweep_weekly_summaries(true);
  perform tests.eq($q$ select count(*) from public.notifications where company_id = tests.id('company_a') and type = 'report.weekly'
                      and body like '%Alerts raised:%' and body like '%Maintenance completed:%' $q$,
                   (select count(*)::int from public.company_members where company_id = tests.id('company_a') and role in ('owner', 'admin', 'warehouse_manager')),
                   'weekly summary goes to owners, admins and managers');
  perform tests.eq($q$ select least(count(*), 1) from public.notification_deliveries where channel = 'email' and subject like 'Weekly summary for %' $q$, 1, 'weekly summary e-mail is queued');
  perform tests.eq('select private.sweep_weekly_summaries(true)', 0, 'sent once a week');

  -- Automation log
  delete from public.automation_runs;
  perform tests.as_service();
  perform public.run_sweeps();
  perform public.run_housekeeping();
  perform tests.as_postgres();
  perform tests.eq($q$ select count(*) from public.automation_runs where job = 'sweeps' and status = 'ok' and finished_at >= started_at
                      and result ? 'escalations' and result ? 'auto_incidents' and result ? 'weekly_summaries' $q$, 1, 'each sweep run is logged with its results');
  perform tests.eq($q$ select count(*) from public.automation_runs where job = 'housekeeping' and status = 'ok' $q$, 1, 'housekeeping is logged');
  perform tests.as_user('a0000000-0000-4000-8000-000000000001');
  perform tests.eq('select count(*) from public.automation_runs', 0, 'company owners cannot read the platform log');
  perform tests.as_user('d0000000-0000-4000-8000-000000000001');
  perform tests.eq('select count(*) from public.automation_runs', 2, 'super admins can');
end $$;

\echo 'All extended automation tests passed.'
