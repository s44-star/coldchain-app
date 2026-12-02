-- =============================================================================
-- Automation: alert delay, escalation, phone alerts, daily summary.
-- =============================================================================

do $$
declare
  v_zone uuid; v_sensor uuid; v jsonb; v_alert uuid;
begin
  perform tests.as_postgres();
  insert into public.storage_zones (company_id, warehouse_id, name, type, min_temp_c, max_temp_c, alert_delay_minutes)
  values (tests.id('company_a'), tests.id('wh_a1'), 'Delay chiller', 'refrigerated', 2, 8, 10) returning id into v_zone;
  insert into public.sensors (company_id, warehouse_id, zone_id, name, external_device_id)
  values (tests.id('company_a'), tests.id('wh_a1'), v_zone, 'Delay probe', 'dev-delay') returning id into v_sensor;
  update public.profiles set phone = '+91 98765 43210', phone_alert_channel = 'whatsapp'
  where id = 'a0000000-0000-4000-8000-000000000001';
  update public.companies set critical_temp_excursion_c = 2 where id = tests.id('company_a');
  delete from public.notification_deliveries;

  perform tests.as_service();
  v := public.ingest_readings(v_sensor, jsonb_build_array(jsonb_build_object('recorded_at', now() - interval '30 minutes', 'temperature_c', 5)));
  v := public.ingest_readings(v_sensor, jsonb_build_array(jsonb_build_object('recorded_at', now() - interval '12 minutes', 'temperature_c', 9)));
  perform tests.eq(format('select %s', v ->> 'alerts'), 0, 'first reading over the limit waits for the delay');
  v := public.ingest_readings(v_sensor, jsonb_build_array(jsonb_build_object('recorded_at', now() - interval '6 minutes', 'temperature_c', 9.5)));
  perform tests.eq(format('select %s', v ->> 'alerts'), 0, 'six minutes over a ten-minute delay: still waiting');
  v := public.ingest_readings(v_sensor, jsonb_build_array(jsonb_build_object('recorded_at', now() - interval '1 minute', 'temperature_c', 11)));
  perform tests.eq(format('select %s', v ->> 'alerts'), 1, 'eleven minutes over the limit raises the alert');

  perform tests.as_postgres();
  select id into v_alert from public.alerts where zone_id = v_zone and type = 'temperature_high';
  perform tests.eq(format($q$ select count(*) from public.alerts where id = %L and severity = 'critical' $q$, v_alert), 1, '3 °C over the limit is critical');
  perform tests.eq($q$ select count(*) from public.notification_deliveries where channel = 'whatsapp' and recipient = '+919876543210' and subject like 'Critical: %' $q$, 1, 'critical alert goes to the owner''s WhatsApp');
  perform tests.eq($q$ select count(*) from public.notification_deliveries where channel in ('sms', 'whatsapp') and user_id <> 'a0000000-0000-4000-8000-000000000001' $q$, 0, 'people without a valid number get no phone alert');

  -- A reading back in range, then a short spike: no new alert after resolving.
  update public.alerts set status = 'resolved', resolved_at = now() where id = v_alert;
  perform tests.as_service();
  v := public.ingest_readings(v_sensor, jsonb_build_array(jsonb_build_object('recorded_at', now() - interval '30 seconds', 'temperature_c', 5)));
  v := public.ingest_readings(v_sensor, jsonb_build_array(jsonb_build_object('recorded_at', now(), 'temperature_c', 12)));
  perform tests.eq(format('select %s', v ->> 'alerts'), 0, 'a spike right after recovery waits again');

  -- Escalation
  perform tests.as_postgres();
  delete from public.notification_deliveries;
  update public.alerts set status = 'resolved', resolved_at = now() where company_id = tests.id('company_a') and status <> 'resolved';
  insert into public.alerts (company_id, warehouse_id, zone_id, type, severity, dedupe_key, title, opened_at)
  values (tests.id('company_a'), tests.id('wh_a1'), v_zone, 'sensor_offline', 'warning', 'test:escalation', 'Delay probe offline', now() - interval '20 minutes')
  returning id into v_alert;
  insert into public.alerts (company_id, warehouse_id, zone_id, type, severity, dedupe_key, title, opened_at)
  values (tests.id('company_a'), tests.id('wh_a1'), v_zone, 'sensor_offline', 'warning', 'test:recent', 'Recent alert', now() - interval '5 minutes');

  perform tests.eq('select private.sweep_escalations()', 1, 'only the alert open past the window escalates');
  perform tests.eq($q$ select count(*) from public.notifications n join public.company_members m on m.user_id = n.user_id and m.company_id = n.company_id
                      where n.type = 'alert.escalated' and m.role not in ('owner', 'admin') $q$, 0, 'escalations go to owners and admins only');
  perform tests.eq($q$ select least(count(*), 1) from public.notification_deliveries where channel = 'email' and subject like '[Not acknowledged] %' $q$, 1, 'escalation e-mail is queued');
  perform tests.eq($q$ select count(*) from public.notification_deliveries where channel = 'whatsapp' and subject like 'Not acknowledged: %' $q$, 1, 'escalation goes to the owner''s phone even for a warning');
  perform tests.eq('select private.sweep_escalations()', 0, 'an alert escalates once');

  update public.companies set phone_alerts = false where id = tests.id('company_a');
  update public.alerts set escalated_at = null where id = v_alert;
  delete from public.notification_deliveries;
  perform private.sweep_escalations();
  perform tests.eq($q$ select count(*) from public.notification_deliveries where channel in ('sms', 'whatsapp') $q$, 0, 'company can switch phone alerts off');
  update public.companies set phone_alerts = true where id = tests.id('company_a');

  -- Daily summary (pick a time zone where it is past 08:00 now)
  update public.warehouses set timezone = case when extract(hour from now() at time zone 'UTC') >= 8 then 'UTC' else 'Pacific/Kiritimati' end
  where company_id = tests.id('company_a');
  update public.companies set daily_summary_sent_on = null where id = tests.id('company_a');
  delete from public.notifications where type = 'report.daily';
  delete from public.notification_deliveries;
  perform private.sweep_daily_summaries();
  perform tests.eq($q$ select count(*) from public.notifications n where n.company_id = tests.id('company_a') and n.type = 'report.daily' and n.body like '%Alerts raised:%' $q$,
                   (select count(*)::int from public.company_members where company_id = tests.id('company_a') and role in ('owner', 'admin', 'warehouse_manager')),
                   'summary goes to owners, admins and managers');
  perform tests.eq($q$ select least(count(*), 1) from public.notification_deliveries where channel = 'email' and subject like 'Daily summary for %' $q$, 1, 'summary e-mail is queued');
  perform tests.eq($q$ select count(*) from public.notification_deliveries where channel in ('sms', 'whatsapp') and subject like 'Daily%' $q$, 0, 'summaries never go to phones');
  perform tests.eq($q$ select count(*) from public.notifications where company_id = tests.id('company_a') and type = 'report.daily' and user_id = 'a0000000-0000-4000-8000-000000000001' $q$, 1, 'one summary per person');
  perform private.sweep_daily_summaries();
  perform tests.eq($q$ select count(*) from public.notifications where company_id = tests.id('company_a') and type = 'report.daily' and user_id = 'a0000000-0000-4000-8000-000000000001' $q$, 1, 'sent once a day');

  update public.profiles set phone = null where id = 'a0000000-0000-4000-8000-000000000001';
end $$;

\echo 'All automation tests passed.'
