-- =============================================================================
-- ColdChain OS · stage-14 database changes (generated — do not edit)
-- Paste into Supabase → SQL Editor → Run, once. Run earlier stages first.
-- =============================================================================

-- >>> 0026_sensor_readiness.sql
-- =============================================================================
-- ColdChain OS · 0026_sensor_readiness
-- 1. Calibration: offsets per sensor, calibration records with technician,
--    reference instrument, next due date and certificate; raw values kept
--    beside corrected ones; reminders before and after the due date.
-- 2. Device diagnostics: battery, signal and firmware reported by devices;
--    count of rejected readings.
-- 3. Doors: opening history and repeated-opening alerts.
-- No readings are generated here and nothing switches equipment.
-- =============================================================================

alter type public.alert_type add value if not exists 'door_repeated';
alter type public.report_type add value if not exists 'door_activity';

alter table public.sensors
  add column if not exists temp_offset_c numeric(5, 2) not null default 0 check (temp_offset_c between -10 and 10),
  add column if not exists humidity_offset_pct numeric(5, 2) not null default 0 check (humidity_offset_pct between -20 and 20),
  add column if not exists calibration_due_on date,
  add column if not exists rejected_total bigint not null default 0,
  add column if not exists last_rejected_at timestamptz;
comment on column public.sensors.temp_offset_c is 'Added to every temperature the device sends (from the latest calibration).';

alter table public.sensor_readings
  add column if not exists raw_temperature_c numeric(6, 2),
  add column if not exists raw_humidity_pct numeric(6, 2);
comment on column public.sensor_readings.raw_temperature_c is 'Value as sent by the device when a calibration offset was applied; temperature_c holds the corrected value.';

alter table public.storage_zones
  add column if not exists door_openings_limit integer not null default 0 check (door_openings_limit between 0 and 500),
  add column if not exists door_openings_window_minutes integer not null default 60 check (door_openings_window_minutes between 5 and 1440);
comment on column public.storage_zones.door_openings_limit is 'Alert when a door opens more often than this within the window. 0 = off.';

-- -----------------------------------------------------------------------------
-- Calibration records
-- -----------------------------------------------------------------------------
create table if not exists public.sensor_calibrations (
  id                   uuid primary key default gen_random_uuid(),
  company_id           uuid not null,
  warehouse_id         uuid not null,
  sensor_id            uuid not null,
  calibrated_on        date not null check (calibrated_on <= current_date + 1),
  technician           text not null check (char_length(technician) between 2 and 120),
  reference_instrument text check (char_length(reference_instrument) <= 200),
  temp_offset_c        numeric(5, 2) not null default 0 check (temp_offset_c between -10 and 10),
  humidity_offset_pct  numeric(5, 2) not null default 0 check (humidity_offset_pct between -20 and 20),
  next_due_on          date check (next_due_on is null or next_due_on > calibrated_on),
  certificate_path     text check (char_length(certificate_path) <= 400),
  notes                text check (char_length(notes) <= 2000),
  created_by           uuid references public.profiles (id) on delete set null,
  created_at           timestamptz not null default now(),
  foreign key (sensor_id, warehouse_id, company_id) references public.sensors (id, warehouse_id, company_id) on delete cascade on update cascade
);
comment on table public.sensor_calibrations is 'Calibration history. The newest record sets the sensor''s offsets and next due date. Records cannot be edited.';
create index if not exists sensor_calibrations_sensor_idx on public.sensor_calibrations (sensor_id, calibrated_on desc, created_at desc);
create index if not exists sensor_calibrations_company_idx on public.sensor_calibrations (company_id, warehouse_id);

alter table public.sensor_calibrations enable row level security;
revoke all on public.sensor_calibrations from anon;
revoke update, delete on public.sensor_calibrations from authenticated;
grant select, insert on public.sensor_calibrations to authenticated;
grant all on public.sensor_calibrations to service_role;

drop policy if exists sensor_calibrations_select on public.sensor_calibrations;
create policy sensor_calibrations_select on public.sensor_calibrations for select to authenticated
  using (company_id in (select private.member_company_ids()) or (select private.is_platform_admin()));
drop policy if exists sensor_calibrations_insert on public.sensor_calibrations;
create policy sensor_calibrations_insert on public.sensor_calibrations for insert to authenticated
  with check (warehouse_id in (select private.managed_warehouse_ids())
              and (certificate_path is null or certificate_path like company_id::text || '/' || sensor_id::text || '/%'));

drop trigger if exists sensor_calibrations_stamp_actor on public.sensor_calibrations;
create trigger sensor_calibrations_stamp_actor before insert on public.sensor_calibrations
  for each row execute function private.stamp_actor('created_by');
drop trigger if exists sensor_calibrations_audit on public.sensor_calibrations;
create trigger sensor_calibrations_audit after insert or update or delete on public.sensor_calibrations
  for each row execute function private.audit_row();

-- The newest calibration decides the sensor's offsets and due date, and
-- closes calibration reminders.
create or replace function private.apply_calibration()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  -- The record just entered wins unless another one has a later calibration date.
  if not exists (select 1 from public.sensor_calibrations
                 where sensor_id = new.sensor_id and id <> new.id and calibrated_on > new.calibrated_on) then
    update public.sensors
    set temp_offset_c = new.temp_offset_c,
        humidity_offset_pct = new.humidity_offset_pct,
        calibration_due_on = new.next_due_on
    where id = new.sensor_id;
    update public.alerts
    set status = 'resolved',
        resolution_notes = format('Resolved automatically: calibrated on %s by %s.', new.calibrated_on, new.technician)
    where company_id = new.company_id and status <> 'resolved'
      and dedupe_key like 'sensor:' || new.sensor_id || ':calibration%';
  end if;
  return null;
end;
$$;
drop trigger if exists sensor_calibrations_apply on public.sensor_calibrations;
create trigger sensor_calibrations_apply after insert on public.sensor_calibrations
  for each row execute function private.apply_calibration();

-- Certificates: private bucket, <company_id>/<sensor_id>/<file>
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('calibration-certificates', 'calibration-certificates', false, 10485760,
        array['application/pdf', 'image/jpeg', 'image/png'])
on conflict (id) do update
set public = false, file_size_limit = excluded.file_size_limit, allowed_mime_types = excluded.allowed_mime_types;

drop policy if exists cco_calibration_certificates_select on storage.objects;
create policy cco_calibration_certificates_select on storage.objects for select to authenticated
  using (bucket_id = 'calibration-certificates'
         and (storage.foldername(name))[1] in (select id::text from public.companies where id in (select private.member_company_ids())));
drop policy if exists cco_calibration_certificates_insert on storage.objects;
create policy cco_calibration_certificates_insert on storage.objects for insert to authenticated
  with check (bucket_id = 'calibration-certificates'
              and exists (select 1 from public.sensors s
                          where s.company_id::text = (storage.foldername(name))[1]
                            and s.id::text = (storage.foldername(name))[2]
                            and s.warehouse_id in (select private.managed_warehouse_ids())));
drop policy if exists cco_calibration_certificates_delete on storage.objects;
create policy cco_calibration_certificates_delete on storage.objects for delete to authenticated
  using (bucket_id = 'calibration-certificates'
         and exists (select 1 from public.sensors s
                     where s.company_id::text = (storage.foldername(name))[1]
                       and s.id::text = (storage.foldername(name))[2]
                       and s.warehouse_id in (select private.managed_warehouse_ids()))
         and not exists (select 1 from public.sensor_calibrations c where c.certificate_path = name));

-- Reminders: 14 days before the due date, and when overdue.
create or replace function private.sweep_calibrations()
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  s       record;
  v_count integer := 0;
begin
  for s in
    select se.* from public.sensors se join public.companies c on c.id = se.company_id
    where se.calibration_due_on is not null and se.archived_at is null and se.status <> 'retired'
      and se.calibration_due_on <= current_date + 14
      and c.status not in ('suspended', 'cancelled')
  loop
    if s.calibration_due_on < current_date then
      if not exists (select 1 from public.alerts where company_id = s.company_id and dedupe_key = 'sensor:' || s.id || ':calibration_overdue:' || s.calibration_due_on) then
        perform private.raise_alert(s.company_id, s.warehouse_id, s.zone_id, s.id, 'maintenance_overdue', 'warning',
          'sensor:' || s.id || ':calibration_overdue:' || s.calibration_due_on,
          format('Calibration overdue: %s', s.name),
          format('%s was due for calibration on %s. Readings may drift until it is checked.', s.name, s.calibration_due_on),
          null, null, null);
        v_count := v_count + 1;
      end if;
    elsif not exists (select 1 from public.alerts where company_id = s.company_id and dedupe_key = 'sensor:' || s.id || ':calibration_due:' || s.calibration_due_on) then
      perform private.raise_alert(s.company_id, s.warehouse_id, s.zone_id, s.id, 'maintenance_due', 'info',
        'sensor:' || s.id || ':calibration_due:' || s.calibration_due_on,
        format('Calibration due: %s', s.name),
        format('%s is due for calibration on %s.', s.name, s.calibration_due_on),
        null, null, null);
      v_count := v_count + 1;
    end if;
  end loop;
  return v_count;
end;
$$;
revoke all on function private.sweep_calibrations() from public;

-- -----------------------------------------------------------------------------
-- Device ingestion with calibration and device health
-- -----------------------------------------------------------------------------
create or replace function public.ingest_readings(
  p_sensor_id uuid,
  p_readings  jsonb,
  p_source    public.reading_source default 'device'
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  s            public.sensors%rowtype;
  item         jsonb;
  v_at         timestamptz;
  v_temp       numeric;
  v_hum        numeric;
  v_door       boolean;
  v_power      boolean;
  v_leak       boolean;
  v_raw_temp   numeric;
  v_raw_hum    numeric;
  v_meta       jsonb;
  v_quality    public.reading_quality;
  v_id         bigint;
  v_accepted   integer := 0;
  v_duplicates integer := 0;
  v_rejected   integer := 0;
  v_alerts     integer := 0;
  v_latest     timestamptz;
  v_future     interval;
  v_past       interval;
begin
  if jsonb_typeof(p_readings) <> 'array' or jsonb_array_length(p_readings) > 500 then
    raise exception 'readings must be an array of at most 500 items' using errcode = '22023';
  end if;

  select * into s from public.sensors where id = p_sensor_id for update;
  if not found or s.archived_at is not null or s.status = 'retired' then
    raise exception 'Sensor not found or retired' using errcode = 'P0002';
  end if;

  select make_interval(secs => coalesce((select (value #>> '{}')::integer from public.app_settings where key = 'reading_future_tolerance_seconds'), 300)),
         make_interval(hours => coalesce((select (value #>> '{}')::integer from public.app_settings where key = 'reading_past_tolerance_hours'), 72))
    into v_future, v_past;

  for item in select * from jsonb_array_elements(p_readings) loop
    begin
      v_at   := (item ->> 'recorded_at')::timestamptz;
      v_temp := (item ->> 'temperature_c')::numeric;
      v_hum  := (item ->> 'humidity_pct')::numeric;
      v_door  := (item ->> 'door_open')::boolean;
      v_power := (item ->> 'power_ok')::boolean;
      v_leak  := (item ->> 'water_leak')::boolean;
      -- Optional device health, kept on the sensor.
      if item ? 'battery_pct' or item ? 'rssi_dbm' or item ? 'firmware' then
        v_meta := jsonb_build_object(
          'battery', least(greatest((item ->> 'battery_pct')::numeric, 0), 100),
          'rssi', least(greatest((item ->> 'rssi_dbm')::integer, -150), 0),
          'firmware', left(item ->> 'firmware', 50));
      end if;
    exception when others then
      v_rejected := v_rejected + 1;
      continue;
    end;

    -- Calibration: the corrected value is stored; the raw value is kept beside it.
    v_raw_temp := null;
    v_raw_hum := null;
    if v_temp is not null and coalesce(s.temp_offset_c, 0) <> 0 then
      v_raw_temp := v_temp;
      v_temp := v_temp + s.temp_offset_c;
    end if;
    if v_hum is not null and coalesce(s.humidity_offset_pct, 0) <> 0 then
      v_raw_hum := v_hum;
      v_hum := least(greatest(v_hum + s.humidity_offset_pct, 0), 100);
    end if;

    if v_at is null or (v_temp is null and v_hum is null and v_door is null and v_power is null and v_leak is null)
       or v_at > now() + v_future or v_at < now() - v_past
       or abs(coalesce(v_temp, 0)) >= 10000 or abs(coalesce(v_hum, 0)) >= 10000 then
      v_rejected := v_rejected + 1;
      continue;
    end if;

    v_quality := case
      when (coalesce(v_raw_temp, v_temp) is not null and coalesce(v_raw_temp, v_temp) not between -90 and 60)
        or (coalesce(v_raw_hum, v_hum) is not null and coalesce(v_raw_hum, v_hum) not between 0 and 100)
        then 'invalid'
      else 'ok'
    end;

    insert into public.sensor_readings (company_id, warehouse_id, zone_id, sensor_id, recorded_at, temperature_c, humidity_pct,
                                        raw_temperature_c, raw_humidity_pct, door_open, power_ok, water_leak, source, quality)
    values (s.company_id, s.warehouse_id, s.zone_id, s.id, v_at, round(v_temp, 2), round(v_hum, 2),
            round(v_raw_temp, 2), round(v_raw_hum, 2), v_door, v_power, v_leak, p_source, v_quality)
    on conflict (sensor_id, recorded_at) do nothing
    returning id into v_id;

    if v_id is null then
      v_duplicates := v_duplicates + 1;
    else
      v_accepted := v_accepted + 1;
      v_latest := greatest(v_latest, v_at);
      v_alerts := v_alerts + private.evaluate_reading(v_id);
    end if;
    v_id := null;
  end loop;

  update public.sensors
  set battery_pct      = coalesce((v_meta ->> 'battery')::numeric, battery_pct),
      signal_rssi      = coalesce((v_meta ->> 'rssi')::integer, signal_rssi),
      firmware_version = coalesce(v_meta ->> 'firmware', firmware_version),
      rejected_total   = rejected_total + v_rejected,
      last_rejected_at = case when v_rejected > 0 then now() else last_rejected_at end,
      last_seen_at    = now(),
      last_reading_at = greatest(last_reading_at, v_latest),
      status          = case when status in ('registered', 'offline') and v_latest is not null then 'active'::public.sensor_status else status end
  where id = s.id;

  return jsonb_build_object('accepted', v_accepted, 'duplicates', v_duplicates, 'rejected', v_rejected, 'alerts', v_alerts);
end;
$$;

-- -----------------------------------------------------------------------------
-- Doors: history and repeated openings
-- -----------------------------------------------------------------------------

-- Each opening of each door sensor in a warehouse, with when it closed.
-- Runs with the caller's rights, so RLS limits it to their company.
create or replace function public.door_events(p_warehouse uuid, p_from timestamptz, p_to timestamptz)
returns table (sensor_id uuid, sensor_name text, zone_name text, opened_at timestamptz, closed_at timestamptz, open_minutes numeric, simulated boolean)
language sql
stable
set search_path = ''
as $$
  with states as (
    select r.sensor_id, r.recorded_at, r.door_open, r.source,
           lag(r.door_open) over (partition by r.sensor_id order by r.recorded_at) as prev
    from public.sensor_readings r
    where r.warehouse_id = p_warehouse and r.door_open is not null and r.quality <> 'invalid'
      and r.recorded_at >= p_from - interval '1 day' and r.recorded_at < p_to
  ),
  changes as (
    select sensor_id, recorded_at, door_open, source,
           lead(recorded_at) over (partition by sensor_id order by recorded_at) as next_change
    from states
    where prev is distinct from door_open
  )
  select c.sensor_id, s.name, z.name, c.recorded_at, c.next_change,
         round(extract(epoch from coalesce(c.next_change, least(now(), p_to)) - c.recorded_at) / 60.0, 1),
         c.source = 'simulated'
  from changes c
  join public.sensors s on s.id = c.sensor_id
  left join public.storage_zones z on z.id = s.zone_id
  where c.door_open and c.recorded_at >= p_from and c.recorded_at < p_to
  order by c.recorded_at desc;
$$;
revoke all on function public.door_events(uuid, timestamptz, timestamptz) from public, anon;
grant execute on function public.door_events(uuid, timestamptz, timestamptz) to authenticated, service_role;

create or replace function private.check_door_repeats(p_reading_id bigint)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  r        public.sensor_readings%rowtype;
  z        public.storage_zones%rowtype;
  s        public.sensors%rowtype;
  v_prev   boolean;
  v_opens  integer;
begin
  select * into r from public.sensor_readings where id = p_reading_id;
  if r.door_open is not true or r.zone_id is null then
    return 0;
  end if;
  select * into z from public.storage_zones where id = r.zone_id;
  if z.door_openings_limit = 0 then
    return 0;
  end if;
  -- Only count when the door has just opened.
  select door_open into v_prev from public.sensor_readings
  where sensor_id = r.sensor_id and door_open is not null and recorded_at < r.recorded_at
  order by recorded_at desc limit 1;
  if v_prev is true then
    return 0;
  end if;

  -- Read a day earlier than the window only to know the state before it.
  select count(*) into v_opens from (
    select recorded_at, door_open, lag(door_open) over (order by recorded_at) as prev
    from public.sensor_readings
    where sensor_id = r.sensor_id and door_open is not null and quality <> 'invalid'
      and recorded_at > r.recorded_at - make_interval(mins => z.door_openings_window_minutes) - interval '1 day'
      and recorded_at <= r.recorded_at
  ) t
  where door_open and prev is distinct from true
    and recorded_at > r.recorded_at - make_interval(mins => z.door_openings_window_minutes);

  if v_opens <= z.door_openings_limit then
    return 0;
  end if;
  select * into s from public.sensors where id = r.sensor_id;
  perform private.raise_alert(
    r.company_id, r.warehouse_id, r.zone_id, r.sensor_id, 'door_repeated', 'warning',
    'sensor:' || r.sensor_id || ':door_repeated',
    format('%s%s door opened %s times in %s minutes', case when r.source = 'simulated' then 'Simulated: ' else '' end,
           z.name, v_opens, z.door_openings_window_minutes),
    format('%s: the limit is %s openings per %s minutes. Frequent openings let warm air in; check loading practice.',
           s.name, z.door_openings_limit, z.door_openings_window_minutes),
    r.id, v_opens, z.door_openings_limit);
  return 1;
end;
$$;
revoke all on function private.check_door_repeats(bigint) from public;

create or replace function private.check_states(p_reading_id bigint)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  r        public.sensor_readings%rowtype;
  s        public.sensors%rowtype;
  z        public.storage_zones%rowtype;
  w        public.warehouses%rowtype;
  v_prefix text;
  v_where  text;
  v_count  integer := 0;
begin
  select * into r from public.sensor_readings where id = p_reading_id;
  if not found or r.quality = 'invalid' or (r.door_open is null and r.power_ok is null and r.water_leak is null) then
    return 0;
  end if;
  select * into s from public.sensors where id = r.sensor_id;
  select * into w from public.warehouses where id = r.warehouse_id;
  if r.zone_id is not null then
    select * into z from public.storage_zones where id = r.zone_id;
  end if;
  v_prefix := case when r.source = 'simulated' then 'Simulated: ' else '' end;
  v_where := coalesce(z.name || ' at ' || w.name, w.name);

  -- Door
  if r.door_open is true then
    v_count := v_count + private.check_door(r.sensor_id, r.recorded_at, r.id, r.source = 'simulated');
    v_count := v_count + private.check_door_repeats(r.id);
  elsif r.door_open is false then
    update public.alerts
    set status = 'resolved',
        resolution_notes = format('Resolved automatically: the door was closed at %s UTC.', to_char(r.recorded_at at time zone 'UTC', 'YYYY-MM-DD HH24:MI'))
    where company_id = r.company_id and dedupe_key = 'sensor:' || r.sensor_id || ':door_open' and status <> 'resolved';
  end if;

  -- Power
  if r.power_ok is false then
    perform private.raise_alert(
      r.company_id, r.warehouse_id, r.zone_id, r.sensor_id, 'power_failure', 'critical',
      'sensor:' || r.sensor_id || ':power',
      format('%sPower failure at %s', v_prefix, v_where),
      format('%s reports no mains power since %s UTC. Check the supply and the backup generator; watch the temperature.',
             s.name, to_char(r.recorded_at at time zone 'UTC', 'YYYY-MM-DD HH24:MI')),
      r.id, null, null);
    v_count := v_count + 1;
  elsif r.power_ok is true then
    update public.alerts
    set status = 'resolved',
        resolution_notes = format('Resolved automatically: power was back at %s UTC.', to_char(r.recorded_at at time zone 'UTC', 'YYYY-MM-DD HH24:MI'))
    where company_id = r.company_id and dedupe_key = 'sensor:' || r.sensor_id || ':power' and status <> 'resolved';
  end if;

  -- Water leak: a person must look, so it never closes itself.
  if r.water_leak is true then
    perform private.raise_alert(
      r.company_id, r.warehouse_id, r.zone_id, r.sensor_id, 'water_leak', 'critical',
      'sensor:' || r.sensor_id || ':water_leak',
      format('%sWater detected at %s', v_prefix, v_where),
      format('%s detected water at %s UTC. Check for leaks, defrost water or a blocked drain before stock is damaged.',
             s.name, to_char(r.recorded_at at time zone 'UTC', 'YYYY-MM-DD HH24:MI')),
      r.id, null, null);
    v_count := v_count + 1;
  end if;

  return v_count;
end;
$$;

create or replace function public.run_sweeps()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_started timestamptz := clock_timestamp();
  v_out     jsonb := '{}'::jsonb;
  v_errors  text[] := '{}';
  v_job     text;
  v_n       integer;
begin
  foreach v_job in array array['sensors', 'doors', 'maintenance', 'escalations', 'auto_incidents', 'daily_summaries', 'weekly_summaries', 'calibrations', 'health'] loop
    begin
      v_n := case v_job
        when 'sensors' then public.sweep_sensors()
        when 'doors' then private.sweep_doors()
        when 'maintenance' then public.sweep_maintenance()
        when 'escalations' then private.sweep_escalations()
        when 'auto_incidents' then private.sweep_auto_incidents()
        when 'daily_summaries' then private.sweep_daily_summaries()
        when 'weekly_summaries' then private.sweep_weekly_summaries()
        when 'calibrations' then private.sweep_calibrations()
        when 'health' then private.sweep_health()
      end;
      v_out := v_out || jsonb_build_object(v_job, v_n);
    exception when others then
      v_errors := v_errors || (v_job || ': ' || sqlerrm);
      v_out := v_out || jsonb_build_object(v_job, 'error');
    end;
  end loop;

  insert into public.automation_runs (job, started_at, finished_at, status, result, error)
  values ('sweeps', v_started, clock_timestamp(),
          case when cardinality(v_errors) = 0 then 'ok' else 'error' end,
          v_out, nullif(left(array_to_string(v_errors, E'\n'), 4000), ''));
  return v_out;
end;
$$;
