-- =============================================================================
-- Door, power and water-leak sensors.
-- =============================================================================

do $$
declare
  v_zone uuid; v_door uuid; v_door2 uuid; v_power uuid; v_leak uuid; v jsonb;
  t timestamptz := now();
begin
  perform tests.as_postgres();
  update public.alerts set status = 'resolved', resolved_at = now() where status <> 'resolved';
  insert into public.storage_zones (company_id, warehouse_id, name, type, min_temp_c, max_temp_c, door_alert_minutes)
  values (tests.id('company_a'), tests.id('wh_a1'), 'Dock chiller', 'refrigerated', 2, 8, 10) returning id into v_zone;
  insert into public.sensors (company_id, warehouse_id, zone_id, name, external_device_id, type)
  values (tests.id('company_a'), tests.id('wh_a1'), v_zone, 'Dock door', 'dev-door', 'door') returning id into v_door;
  insert into public.sensors (company_id, warehouse_id, zone_id, name, external_device_id, type)
  values (tests.id('company_a'), tests.id('wh_a1'), v_zone, 'Back door', 'dev-door2', 'door') returning id into v_door2;
  insert into public.sensors (company_id, warehouse_id, zone_id, name, external_device_id, type)
  values (tests.id('company_a'), tests.id('wh_a1'), v_zone, 'Mains monitor', 'dev-power', 'power') returning id into v_power;
  insert into public.sensors (company_id, warehouse_id, zone_id, name, external_device_id, type)
  values (tests.id('company_a'), tests.id('wh_a1'), v_zone, 'Floor probe', 'dev-leak', 'water_leak') returning id into v_leak;

  perform tests.as_service();
  -- Readings with only a state are accepted; empty ones are not.
  v := public.ingest_readings(v_door, jsonb_build_array(jsonb_build_object('recorded_at', t - interval '15 minutes', 'door_open', true)));
  perform tests.eq(format('select %s', v ->> 'accepted'), 1, 'a door-only reading is accepted');
  v := public.ingest_readings(v_door, jsonb_build_array(jsonb_build_object('recorded_at', t - interval '14 minutes')));
  perform tests.eq(format('select %s', v ->> 'rejected'), 1, 'a reading without any value is rejected');

  -- Door: short opening is fine, long opening alerts, closing resolves
  v := public.ingest_readings(v_door, jsonb_build_array(jsonb_build_object('recorded_at', t - interval '12 minutes', 'door_open', true)));
  perform tests.eq(format('select %s', v ->> 'alerts'), 0, 'open for three minutes: no alert');
  v := public.ingest_readings(v_door, jsonb_build_array(jsonb_build_object('recorded_at', t - interval '2 minutes', 'door_open', true)));
  perform tests.eq(format('select %s', v ->> 'alerts'), 1, 'open for thirteen minutes: alert');
  perform tests.eq($q$ select count(*) from public.alerts where type = 'door_open' and status = 'open' and severity = 'warning'
                      and title = 'Dock chiller door open for 13 minutes' $q$, 1, 'door alert says where and how long');
  v := public.ingest_readings(v_door, jsonb_build_array(jsonb_build_object('recorded_at', t - interval '1 minute', 'door_open', false)));
  perform tests.eq($q$ select count(*) from public.alerts where type = 'door_open' and status = 'resolved'
                      and resolution_notes like 'Resolved automatically: the door was closed at %' $q$, 1, 'closing the door resolves the alert');
  v := public.ingest_readings(v_door, jsonb_build_array(jsonb_build_object('recorded_at', t, 'door_open', true)));
  perform tests.eq(format('select %s', v ->> 'alerts'), 0, 'reopened just now: the clock starts again');

  -- Door that reports only when it changes: the sweep catches it
  v := public.ingest_readings(v_door2, jsonb_build_array(jsonb_build_object('recorded_at', t - interval '35 minutes', 'door_open', true)));
  perform tests.eq(format('select %s', v ->> 'alerts'), 0, 'first open event: no alert yet');
  perform tests.as_postgres();
  perform private.sweep_doors();
  perform tests.as_service();
  perform tests.eq(format($q$ select count(*) from public.alerts where sensor_id = %L and type = 'door_open' and status = 'open' and severity = 'critical' $q$, v_door2), 1,
                   'the sweep flags a door open three times longer than allowed as critical');

  -- Power: critical at once, resolved when it returns
  v := public.ingest_readings(v_power, jsonb_build_array(jsonb_build_object('recorded_at', t - interval '5 minutes', 'power_ok', false)));
  perform tests.eq($q$ select count(*) from public.alerts where type = 'power_failure' and status = 'open' and severity = 'critical'
                      and title = 'Power failure at Dock chiller at Rotterdam Port Hub' and observed_value is null $q$, 1, 'power failure is critical at once');
  v := public.ingest_readings(v_power, jsonb_build_array(jsonb_build_object('recorded_at', t - interval '1 minute', 'power_ok', true)));
  perform tests.eq($q$ select count(*) from public.alerts where type = 'power_failure' and status = 'resolved'
                      and resolution_notes like 'Resolved automatically: power was back at %' $q$, 1, 'power back resolves the alert');

  -- Water: critical, never closes itself
  v := public.ingest_readings(v_leak, jsonb_build_array(jsonb_build_object('recorded_at', t - interval '3 minutes', 'water_leak', true)));
  perform tests.eq($q$ select count(*) from public.alerts where type = 'water_leak' and status = 'open' and severity = 'critical' and title like 'Water detected at Dock chiller%' $q$, 1, 'water is critical at once');
  v := public.ingest_readings(v_leak, jsonb_build_array(jsonb_build_object('recorded_at', t - interval '1 minute', 'water_leak', false)));
  perform tests.eq($q$ select count(*) from public.alerts where type = 'water_leak' and status = 'open' $q$, 1, 'a leak stays open until a person resolves it');

  -- An unresolved leak opens an incident
  perform tests.as_postgres();
  update public.companies set auto_incident_minutes = 30 where id = tests.id('company_a');
  alter table public.alerts disable trigger user;
  update public.alerts set opened_at = now() - interval '40 minutes' where type = 'water_leak' and status = 'open';
  alter table public.alerts enable trigger user;
  perform private.sweep_auto_incidents();
  perform tests.eq($q$ select count(*) from public.incidents where created_automatically and title like 'Automatic: Water detected at Dock chiller%'
                      and description not like '%Last value:%' $q$, 1, 'an unresolved leak opens an incident');

  perform tests.as_service();
  v := public.run_sweeps();
  perform tests.eq(format('select %s', (v ? 'doors')::int), 1, 'door check runs every 5 minutes');
end $$;

\echo 'All door, power and leak tests passed.'
