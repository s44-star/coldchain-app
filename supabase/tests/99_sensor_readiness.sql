-- =============================================================================
-- Calibration, device diagnostics, door history and repeated openings.
-- =============================================================================

do $$
declare v_zone uuid; v_s uuid; v_door uuid; v jsonb; t timestamptz := now();
begin
  perform tests.as_postgres();
  update public.alerts set status = 'resolved', resolved_at = now() where status <> 'resolved';
  insert into public.storage_zones (company_id, warehouse_id, name, type, min_temp_c, max_temp_c, door_openings_limit, door_openings_window_minutes)
  values (tests.id('company_a'), tests.id('wh_a1'), 'Calib room', 'refrigerated', 2, 8, 2, 60) returning id into v_zone;
  insert into public.sensors (company_id, warehouse_id, zone_id, name, external_device_id, type)
  values (tests.id('company_a'), tests.id('wh_a1'), v_zone, 'Calib probe', 'dev-calib', 'temperature_humidity') returning id into v_s;
  insert into public.sensors (company_id, warehouse_id, zone_id, name, external_device_id, type)
  values (tests.id('company_a'), tests.id('wh_a1'), v_zone, 'Calib door', 'dev-calib-door', 'door') returning id into v_door;

  -- Calibration records: managers of the warehouse only, never edited
  perform tests.as_user('a0000000-0000-4000-8000-000000000005');
  perform tests.throws(format($q$ insert into public.sensor_calibrations (company_id, warehouse_id, sensor_id, calibrated_on, technician) values (%L, %L, %L, current_date, 'Viewer') $q$,
                       tests.id('company_a'), tests.id('wh_a1'), v_s), 'viewers cannot record calibrations', 'row-level security');
  perform tests.as_user('a0000000-0000-4000-8000-000000000003');  -- manager of wh_a1
  insert into public.sensor_calibrations (company_id, warehouse_id, sensor_id, calibrated_on, technician, reference_instrument, temp_offset_c, humidity_offset_pct, next_due_on)
  values (tests.id('company_a'), tests.id('wh_a1'), v_s, current_date, 'R. Kumar', 'Fluke 1524 #A123', -0.5, 2, current_date + 365);
  perform tests.throws(format($q$ insert into public.sensor_calibrations (company_id, warehouse_id, sensor_id, calibrated_on, technician, certificate_path) values (%L, %L, %L, current_date, 'X Y', 'other/path.pdf') $q$,
                       tests.id('company_a'), tests.id('wh_a1'), v_s), 'certificates must sit under the sensor''s folder', 'row-level security');
  perform tests.throws(format($q$ update public.sensor_calibrations set technician = 'Changed' where sensor_id = %L $q$, v_s), 'calibration records cannot be edited', 'permission denied');
  perform tests.as_postgres();
  perform tests.eq(format($q$ select count(*) from public.sensors where id = %L and temp_offset_c = -0.5 and humidity_offset_pct = 2 and calibration_due_on = current_date + 365 $q$, v_s), 1,
                   'the newest calibration sets offsets and due date');
  insert into public.sensor_calibrations (company_id, warehouse_id, sensor_id, calibrated_on, technician, temp_offset_c)
  values (tests.id('company_a'), tests.id('wh_a1'), v_s, current_date - 400, 'Old record', 3);
  perform tests.eq(format($q$ select count(*) from public.sensors where id = %L and temp_offset_c = -0.5 $q$, v_s), 1, 'entering an older record does not override the newest');

  -- Offsets are applied; raw values kept; device health stored; rejections counted
  perform tests.as_service();
  v := public.ingest_readings(v_s, jsonb_build_array(
    jsonb_build_object('recorded_at', t - interval '2 minutes', 'temperature_c', 5.0, 'humidity_pct', 99, 'battery_pct', 87, 'rssi_dbm', -67, 'firmware', 'cc-esp32 1.0.0'),
    jsonb_build_object('recorded_at', t - interval '1 minute')));
  perform tests.eq(format('select %s', v ->> 'rejected'), 1, 'empty reading rejected');
  perform tests.as_postgres();
  perform tests.eq(format($q$ select count(*) from public.sensor_readings where sensor_id = %L and temperature_c = 4.5 and raw_temperature_c = 5.0 and humidity_pct = 100 and raw_humidity_pct = 99 $q$, v_s), 1,
                   'corrected value stored, raw value kept, humidity capped at 100');
  perform tests.eq(format($q$ select count(*) from public.sensors where id = %L and battery_pct = 87 and signal_rssi = -67 and firmware_version = 'cc-esp32 1.0.0' and rejected_total = 1 and last_rejected_at is not null $q$, v_s), 1,
                   'device health and rejections are recorded on the sensor');

  -- Calibration reminders
  update public.sensors set calibration_due_on = current_date + 7 where id = v_s;
  perform private.sweep_calibrations();
  perform tests.eq(format($q$ select count(*) from public.alerts where sensor_id = %L and type = 'maintenance_due' and title = 'Calibration due: Calib probe' $q$, v_s), 1, 'reminder two weeks before');
  update public.sensors set calibration_due_on = current_date - 1 where id = v_s;
  perform private.sweep_calibrations();
  perform private.sweep_calibrations();
  perform tests.eq(format($q$ select count(*) from public.alerts where sensor_id = %L and type = 'maintenance_overdue' and title = 'Calibration overdue: Calib probe' $q$, v_s), 1, 'overdue alert, once');
  insert into public.sensor_calibrations (company_id, warehouse_id, sensor_id, calibrated_on, technician, next_due_on)
  values (tests.id('company_a'), tests.id('wh_a1'), v_s, current_date, 'R. Kumar', current_date + 365);
  perform tests.eq(format($q$ select count(*) from public.alerts where sensor_id = %L and dedupe_key like '%%calibration%%' and status <> 'resolved' $q$, v_s), 0, 'a new calibration closes the reminders');

  -- Doors: repeated openings and history
  perform tests.as_service();
  v := public.ingest_readings(v_door, (
    select jsonb_agg(jsonb_build_object('recorded_at', t - make_interval(mins => m), 'door_open', o) order by m desc)
    from (values (50, true), (49, false), (40, true), (39, false), (30, true), (29, false)) x (m, o)));
  perform tests.eq(format($q$ select count(*) from public.alerts where sensor_id = %L and type = 'door_repeated' and status = 'open'
                            and title = 'Calib room door opened 3 times in 60 minutes' $q$, v_door), 1, 'third opening in an hour alerts (limit 2)');
  perform tests.as_user('a0000000-0000-4000-8000-000000000005');
  perform tests.eq(format($q$ select count(*) from public.door_events(%L, now() - interval '2 hours', now() + interval '1 minute') where sensor_id = %L and open_minutes = 1 $q$, tests.id('wh_a1'), v_door), 3,
                   'door history lists each opening with its duration');
  perform tests.as_user('b0000000-0000-4000-8000-000000000001');
  perform tests.eq(format($q$ select count(*) from public.door_events(%L, now() - interval '2 hours', now()) $q$, tests.id('wh_a1')), 0, 'other companies see no door history');
  perform tests.eq('select count(*) from public.sensor_calibrations', 0, 'nor calibrations');

  perform tests.as_service();
  perform tests.eq($q$ select (public.run_sweeps() ? 'calibrations')::int $q$, 1, 'calibration check runs every 5 minutes');
end $$;

\echo 'All sensor readiness tests passed.'
