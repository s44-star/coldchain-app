-- =============================================================================
-- ColdChain OS · stage-12 database changes (generated — do not edit)
-- Paste into Supabase → SQL Editor → Run, once. Run earlier stages first.
-- =============================================================================

-- >>> 0024_door_power_leak.sql
-- =============================================================================
-- ColdChain OS · 0024_door_power_leak
-- On/off sensors next to temperature and humidity:
--   door_open   true = open      → alert when open longer than the zone allows
--   power_ok    false = no power → critical alert at once, closes when power returns
--   water_leak  true = wet       → critical alert at once, stays open until a person resolves it
-- Devices should report their state every interval (heartbeat) so a silent
-- device is still flagged offline. Nothing here switches equipment.
-- =============================================================================

alter type public.alert_type add value if not exists 'door_open';
alter type public.alert_type add value if not exists 'power_failure';
alter type public.alert_type add value if not exists 'water_leak';
alter type public.sensor_type add value if not exists 'door';
alter type public.sensor_type add value if not exists 'power';
alter type public.sensor_type add value if not exists 'water_leak';
alter type public.sensor_type add value if not exists 'multi';

alter table public.sensor_readings
  add column if not exists door_open  boolean,
  add column if not exists power_ok   boolean,
  add column if not exists water_leak boolean;

-- A reading must carry at least one value (was: temperature or humidity).
do $$
declare v_name text;
begin
  for v_name in
    select conname from pg_constraint
    where conrelid = 'public.sensor_readings'::regclass and contype = 'c'
      and pg_get_constraintdef(oid) ilike '%temperature_c IS NOT NULL%humidity_pct IS NOT NULL%'
      and pg_get_constraintdef(oid) not ilike '%door_open%'
  loop
    execute format('alter table public.sensor_readings drop constraint %I', v_name);
  end loop;
end;
$$;
alter table public.sensor_readings drop constraint if exists sensor_readings_has_value;
alter table public.sensor_readings add constraint sensor_readings_has_value
  check (temperature_c is not null or humidity_pct is not null or door_open is not null or power_ok is not null or water_leak is not null);

alter table public.storage_zones
  add column if not exists door_alert_minutes integer not null default 10
    check (door_alert_minutes between 1 and 240);
comment on column public.storage_zones.door_alert_minutes is 'Alert when a door in this zone stays open longer than this.';

create index if not exists sensor_readings_door_idx on public.sensor_readings (sensor_id, recorded_at desc) where door_open is not null;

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
    exception when others then
      v_rejected := v_rejected + 1;
      continue;
    end;

    if v_at is null or (v_temp is null and v_hum is null and v_door is null and v_power is null and v_leak is null)
       or v_at > now() + v_future or v_at < now() - v_past
       or abs(coalesce(v_temp, 0)) >= 10000 or abs(coalesce(v_hum, 0)) >= 10000 then
      v_rejected := v_rejected + 1;
      continue;
    end if;

    v_quality := case
      when (v_temp is not null and v_temp not between -90 and 60) or (v_hum is not null and v_hum not between 0 and 100)
        then 'invalid'
      else 'ok'
    end;

    insert into public.sensor_readings (company_id, warehouse_id, zone_id, sensor_id, recorded_at, temperature_c, humidity_pct,
                                        door_open, power_ok, water_leak, source, quality)
    values (s.company_id, s.warehouse_id, s.zone_id, s.id, v_at, round(v_temp, 2), round(v_hum, 2),
            v_door, v_power, v_leak, p_source, v_quality)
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
  set last_seen_at    = now(),
      last_reading_at = greatest(last_reading_at, v_latest),
      status          = case when status in ('registered', 'offline') and v_latest is not null then 'active'::public.sensor_status else status end
  where id = s.id;

  return jsonb_build_object('accepted', v_accepted, 'duplicates', v_duplicates, 'rejected', v_rejected, 'alerts', v_alerts);
end;
$$;

-- -----------------------------------------------------------------------------
-- Door: how long has it been open?
-- -----------------------------------------------------------------------------
create or replace function private.door_open_since(p_sensor uuid, p_until timestamptz)
returns timestamptz
language sql
stable
security definer
set search_path = ''
as $$
  with last_closed as (
    select max(recorded_at) as at from public.sensor_readings
    where sensor_id = p_sensor and door_open = false and recorded_at <= p_until and quality <> 'invalid'
  )
  select min(r.recorded_at)
  from public.sensor_readings r, last_closed
  where r.sensor_id = p_sensor and r.door_open = true and r.recorded_at <= p_until and r.quality <> 'invalid'
    and r.recorded_at > coalesce(last_closed.at, '-infinity'::timestamptz);
$$;

-- Raises the door alert once the door has been open long enough. Used on each
-- reading and by the 5-minute sweep (devices that report only on change).
create or replace function private.check_door(p_sensor uuid, p_at timestamptz, p_reading bigint, p_simulated boolean)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  s       public.sensors%rowtype;
  z       public.storage_zones%rowtype;
  w       public.warehouses%rowtype;
  v_since timestamptz;
  v_mins  numeric;
  v_limit integer;
  v_where text;
begin
  select * into s from public.sensors where id = p_sensor;
  select * into w from public.warehouses where id = s.warehouse_id;
  if s.zone_id is not null then
    select * into z from public.storage_zones where id = s.zone_id;
  end if;
  v_limit := coalesce(z.door_alert_minutes, 10);
  v_since := private.door_open_since(p_sensor, p_at);
  if v_since is null then
    return 0;
  end if;
  v_mins := extract(epoch from (p_at - v_since)) / 60.0;
  if v_mins < v_limit then
    return 0;
  end if;
  v_where := coalesce(z.name, w.name);
  perform private.raise_alert(
    s.company_id, s.warehouse_id, s.zone_id, s.id, 'door_open',
    case when v_mins >= v_limit * 3 then 'critical' else 'warning' end::public.alert_severity,
    'sensor:' || s.id || ':door_open',
    format('%s%s door open for %s minutes', case when p_simulated then 'Simulated: ' else '' end, v_where, floor(v_mins)),
    format('%s reports the door open since %s UTC; the limit is %s minutes. Close the door and check the temperature.',
           s.name, to_char(v_since at time zone 'UTC', 'YYYY-MM-DD HH24:MI'), v_limit),
    p_reading, round(v_mins), v_limit);
  return 1;
end;
$$;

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

revoke all on function private.door_open_since(uuid, timestamptz) from public;
revoke all on function private.check_door(uuid, timestamptz, bigint, boolean) from public;
revoke all on function private.check_states(bigint) from public;

create or replace function private.evaluate_reading(p_reading_id bigint)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  r        public.sensor_readings%rowtype;
  z        public.storage_zones%rowtype;
  c        public.companies%rowtype;
  v_prefix text;
  v_count  integer := 0;
  v_key    text;
begin
  select * into r from public.sensor_readings where id = p_reading_id;
  if not found or r.zone_id is null or r.quality = 'invalid' then
    return 0;
  end if;
  select * into z from public.storage_zones where id = r.zone_id;
  if z.archived_at is not null then
    return 0;
  end if;
  select * into c from public.companies where id = r.company_id;
  v_prefix := case when r.source = 'simulated' then 'Simulated: ' else '' end;

  if r.temperature_c is not null and z.max_temp_c is not null and r.temperature_c > z.max_temp_c then
    v_key := 'zone:' || z.id || ':temperature_high';
    if private.should_alert(r.company_id, v_key, z.id, r.recorded_at, 'temp', 'high', z.max_temp_c, z.alert_delay_minutes) then
      perform private.raise_alert(
        r.company_id, r.warehouse_id, r.zone_id, r.sensor_id, 'temperature_high',
        case when r.temperature_c - z.max_temp_c > c.critical_temp_excursion_c then 'critical' else 'warning' end::public.alert_severity,
        'zone:' || z.id || ':temperature_high',
        format('%s%s above %s °C', v_prefix, z.name, trim_scale(z.max_temp_c)),
        format('%s °C recorded at %s UTC; limit is %s °C.', trim_scale(r.temperature_c), to_char(r.recorded_at at time zone 'UTC', 'YYYY-MM-DD HH24:MI'), trim_scale(z.max_temp_c)),
        r.id, r.temperature_c, z.max_temp_c);
      v_count := v_count + 1;
    end if;
  elsif r.temperature_c is not null and z.min_temp_c is not null and r.temperature_c < z.min_temp_c then
    v_key := 'zone:' || z.id || ':temperature_low';
    if private.should_alert(r.company_id, v_key, z.id, r.recorded_at, 'temp', 'low', z.min_temp_c, z.alert_delay_minutes) then
      perform private.raise_alert(
        r.company_id, r.warehouse_id, r.zone_id, r.sensor_id, 'temperature_low',
        case when z.min_temp_c - r.temperature_c > c.critical_temp_excursion_c then 'critical' else 'warning' end::public.alert_severity,
        'zone:' || z.id || ':temperature_low',
        format('%s%s below %s °C', v_prefix, z.name, trim_scale(z.min_temp_c)),
        format('%s °C recorded at %s UTC; limit is %s °C.', trim_scale(r.temperature_c), to_char(r.recorded_at at time zone 'UTC', 'YYYY-MM-DD HH24:MI'), trim_scale(z.min_temp_c)),
        r.id, r.temperature_c, z.min_temp_c);
      v_count := v_count + 1;
    end if;
  end if;

  if r.humidity_pct is not null and z.max_humidity_pct is not null and r.humidity_pct > z.max_humidity_pct then
    v_key := 'zone:' || z.id || ':humidity_high';
    if private.should_alert(r.company_id, v_key, z.id, r.recorded_at, 'hum', 'high', z.max_humidity_pct, z.alert_delay_minutes) then
      perform private.raise_alert(
        r.company_id, r.warehouse_id, r.zone_id, r.sensor_id, 'humidity_high',
        case when r.humidity_pct - z.max_humidity_pct > c.critical_humidity_excursion then 'critical' else 'warning' end::public.alert_severity,
        'zone:' || z.id || ':humidity_high',
        format('%s%s humidity above %s %%', v_prefix, z.name, trim_scale(z.max_humidity_pct)),
        format('%s %%RH recorded; limit is %s %%RH.', trim_scale(r.humidity_pct), trim_scale(z.max_humidity_pct)),
        r.id, r.humidity_pct, z.max_humidity_pct);
      v_count := v_count + 1;
    end if;
  elsif r.humidity_pct is not null and z.min_humidity_pct is not null and r.humidity_pct < z.min_humidity_pct then
    v_key := 'zone:' || z.id || ':humidity_low';
    if private.should_alert(r.company_id, v_key, z.id, r.recorded_at, 'hum', 'low', z.min_humidity_pct, z.alert_delay_minutes) then
      perform private.raise_alert(
        r.company_id, r.warehouse_id, r.zone_id, r.sensor_id, 'humidity_low',
        case when z.min_humidity_pct - r.humidity_pct > c.critical_humidity_excursion then 'critical' else 'warning' end::public.alert_severity,
        'zone:' || z.id || ':humidity_low',
        format('%s%s humidity below %s %%', v_prefix, z.name, trim_scale(z.min_humidity_pct)),
        format('%s %%RH recorded; limit is %s %%RH.', trim_scale(r.humidity_pct), trim_scale(z.min_humidity_pct)),
        r.id, r.humidity_pct, z.min_humidity_pct);
      v_count := v_count + 1;
    end if;
  end if;

  -- Early warnings from the trend of recent readings.
  v_count := v_count + private.check_trends(p_reading_id);
  -- Door, power and water-leak states.
  v_count := v_count + private.check_states(p_reading_id);

  return v_count;
end;
$$;

-- Power failures, water leaks and doors left open also open incidents when critical.
create or replace function private.sweep_auto_incidents()
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  a        record;
  v_stats  record;
  v_ack    text;
  v_id     uuid;
  v_count  integer := 0;
begin
  for a in
    select al.*, c.auto_incident_minutes, z.name as zone_name, w.name as warehouse_name
    from public.alerts al
    join public.companies c on c.id = al.company_id
    join public.warehouses w on w.id = al.warehouse_id
    left join public.storage_zones z on z.id = al.zone_id
    where al.status <> 'resolved'
      and al.severity = 'critical'
      and al.type in ('temperature_high', 'temperature_low', 'humidity_high', 'humidity_low', 'sensor_offline', 'missing_readings', 'power_failure', 'water_leak', 'door_open')
      and c.auto_incident_minutes > 0
      and c.status not in ('suspended', 'cancelled')
      and al.opened_at <= now() - make_interval(mins => c.auto_incident_minutes)
      and not exists (select 1 from public.incidents i where i.company_id = al.company_id and i.alert_id = al.id)
    order by al.opened_at
    limit 50
  loop
    select count(*) as n,
           count(*) filter (where source = 'simulated') as nsim,
           count(*) filter (where source = 'manual') as nmanual,
           min(temperature_c) as tmin, max(temperature_c) as tmax,
           min(humidity_pct) as hmin, max(humidity_pct) as hmax
      into v_stats
    from public.sensor_readings
    where zone_id = a.zone_id and recorded_at >= a.opened_at - interval '15 minutes' and quality <> 'invalid';

    v_ack := case when a.acknowledged_at is not null
                  then 'yes, at ' || to_char(a.acknowledged_at at time zone 'UTC', 'YYYY-MM-DD HH24:MI') || ' UTC'
                  else 'not yet' end;

    insert into public.incidents (company_id, warehouse_id, zone_id, alert_id, title, description, severity, occurred_at, created_automatically)
    values (
      a.company_id, a.warehouse_id, a.zone_id, a.id,
      left('Automatic: ' || a.title, 200),
      left(concat_ws(E'\n',
        format('Opened automatically because this critical alert was still unresolved after %s minutes.', a.auto_incident_minutes),
        '',
        'Alert: ' || a.title,
        'Where: ' || coalesce(a.zone_name || ' at ', '') || a.warehouse_name,
        'Alert opened: ' || to_char(a.opened_at at time zone 'UTC', 'YYYY-MM-DD HH24:MI') || ' UTC',
        case when a.observed_value is not null
             then format('Last value: %s (limit %s); detected %s times.', trim_scale(a.observed_value), coalesce(trim_scale(a.threshold_value)::text, '-'), a.trigger_count) end,
        'Acknowledged: ' || v_ack,
        case when coalesce(v_stats.n, 0) = 0
             then 'Readings since the alert: none received.'
             else format('Readings since the alert: %s%s%s.', v_stats.n,
                         case when v_stats.tmin is not null then format(', temperature %s to %s °C', trim_scale(v_stats.tmin), trim_scale(v_stats.tmax)) else '' end,
                         case when v_stats.hmin is not null then format(', humidity %s to %s %%RH', trim_scale(v_stats.hmin), trim_scale(v_stats.hmax)) else '' end)
                  || case when v_stats.nsim > 0 then format(' %s of them are simulated, not measurements.', v_stats.nsim) else '' end
                  || case when v_stats.nmanual > 0 then format(' %s were entered by hand.', v_stats.nmanual) else '' end end,
        '',
        'Record the root cause, corrective action and product decision on this incident.'
      ), 5000),
      a.severity, a.opened_at, true
    )
    returning id into v_id;

    insert into public.notifications (company_id, user_id, type, severity, title, body, link)
    select a.company_id, m.user_id, 'incident.created', a.severity,
           left('Incident opened automatically: ' || a.title, 200),
           left(format('The critical alert was still unresolved after %s minutes, so an incident was opened to record the investigation.', a.auto_incident_minutes), 2000),
           '/app/incidents/' || v_id
    from public.company_members m
    where m.company_id = a.company_id and m.role in ('owner', 'admin', 'warehouse_manager');

    v_count := v_count + 1;
  end loop;
  return v_count;
end;
$$;

-- Doors whose device only reports on change: checked every 5 minutes.
create or replace function private.sweep_doors()
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  rec     record;
  v_count integer := 0;
begin
  for rec in
    select distinct on (r.sensor_id) r.sensor_id, r.id, r.door_open, r.source
    from public.sensor_readings r
    join public.sensors s on s.id = r.sensor_id
    where r.door_open is not null and r.quality <> 'invalid'
      and r.recorded_at > now() - interval '1 day'
      and s.archived_at is null and s.status <> 'retired'
    order by r.sensor_id, r.recorded_at desc
  loop
    if rec.door_open then
      v_count := v_count + private.check_door(rec.sensor_id, now(), rec.id, rec.source = 'simulated');
    end if;
  end loop;
  return v_count;
end;
$$;

revoke all on function private.sweep_doors() from public;

-- p_force skips the Monday-08:00 check (used by tests and for a manual resend).
create or replace function private.sweep_weekly_summaries(p_force boolean default false)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  c        record;
  v_tz     text;
  v_today  date;
  v_from   timestamptz;
  v_to     timestamptz;
  v_lines  text;
  v_more   integer;
  v_alerts text;
  v_nalert integer;
  v_inc    integer;
  v_done   integer;
  v_late   integer;
  v_off    integer;
  v_body   text;
  v_sent   integer := 0;
begin
  for c in
    select co.*
    from public.companies co
    where co.weekly_summary
      and co.status not in ('suspended', 'cancelled')
      and exists (select 1 from public.sensors s where s.company_id = co.id and s.status <> 'retired')
  loop
    select coalesce((select w.timezone from public.warehouses w
                     where w.company_id = c.id and w.archived_at is null order by w.created_at limit 1), 'UTC')
      into v_tz;
    v_today := (now() at time zone v_tz)::date;
    continue when not p_force and extract(isodow from v_today) <> 1;   -- Mondays
    continue when not p_force and extract(hour from now() at time zone v_tz) < 8;
    continue when c.weekly_summary_sent_on is not null and c.weekly_summary_sent_on >= v_today;
    continue when not c.is_demo
      and coalesce(c.trial_ends_at, '-infinity'::timestamptz) < now()
      and not exists (select 1 from public.customer_subscriptions cs
                      where cs.company_id = c.id and cs.current_period_end > now() - interval '3 days');

    v_from := ((v_today - 7)::timestamp) at time zone v_tz;
    v_to   := (v_today::timestamp) at time zone v_tz;

    with z as (
      select w.name as wname, sz.name as zname, sz.min_temp_c, sz.max_temp_c,
             min(r.temperature_c) as tmin, max(r.temperature_c) as tmax, avg(r.temperature_c) as tavg,
             count(r.temperature_c) as n,
             count(r.temperature_c) filter (where (sz.max_temp_c is not null and r.temperature_c > sz.max_temp_c)
                                               or (sz.min_temp_c is not null and r.temperature_c < sz.min_temp_c)) as nout,
             count(r.id) filter (where r.source = 'simulated') as nsim
      from public.storage_zones sz
      join public.warehouses w on w.id = sz.warehouse_id
      left join public.sensor_readings r
        on r.zone_id = sz.id and r.recorded_at >= v_from and r.recorded_at < v_to and r.quality <> 'invalid'
      where sz.company_id = c.id and sz.archived_at is null and w.archived_at is null
      group by w.name, sz.name, sz.min_temp_c, sz.max_temp_c
      order by w.name, sz.name
    ),
    numbered as (select z.*, row_number() over () as rn, count(*) over () as total from z)
    select string_agg(
             '• ' || wname || ' / ' || zname || ': ' ||
             case when n = 0 then 'no readings'
                  else format('min %s °C, max %s °C, average %s °C; %s%% of %s readings outside the limits',
                              trim_scale(tmin), trim_scale(tmax), trim_scale(round(tavg, 1)),
                              trim_scale(round(100.0 * nout / n, 1)), n)
                       || case when nsim > 0 then format(' (%s simulated)', nsim) else '' end end,
             E'\n' order by rn) filter (where rn <= 20),
           greatest(max(total) - 20, 0)
      into v_lines, v_more
    from numbered;

    select string_agg(format('%s %s', n, lower(label)), ', ' order by n desc), coalesce(sum(n), 0)
      into v_alerts, v_nalert
    from (
      select count(*) as n,
             case type::text
               when 'temperature_high' then 'Temperature too high' when 'temperature_low' then 'Temperature too low'
               when 'humidity_high' then 'Humidity too high' when 'humidity_low' then 'Humidity too low'
               when 'sensor_offline' then 'Sensor offline' when 'missing_readings' then 'Missing readings'
               when 'trend_warning' then 'Early warnings' when 'maintenance_due' then 'Maintenance reminders'
               when 'maintenance_overdue' then 'Maintenance overdue'
               when 'door_open' then 'Doors left open' when 'power_failure' then 'Power failures'
               when 'water_leak' then 'Water leaks' else type::text end as label
      from public.alerts where company_id = c.id and opened_at >= v_from and opened_at < v_to
      group by type
    ) t;

    select count(*) into v_inc from public.incidents where company_id = c.id and occurred_at >= v_from and occurred_at < v_to;
    select count(*) into v_done from public.maintenance_tasks where company_id = c.id and completed_at >= v_from and completed_at < v_to;
    select count(*) into v_late from public.maintenance_tasks where company_id = c.id and status in ('pending', 'in_progress') and due_at < now();
    select count(*) into v_off from public.sensors where company_id = c.id and status = 'offline';

    v_body := left(
      format(E'Week of %s to %s at %s:\n\n', to_char(v_today - 7, 'DD Mon'), to_char(v_today - 1, 'DD Mon YYYY'), c.name) ||
      coalesce(v_lines, 'No zones set up yet.') ||
      case when coalesce(v_more, 0) > 0 then format(E'\n• and %s more zones', v_more) else '' end ||
      format(E'\n\nAlerts raised: %s%s\nIncidents opened: %s\nMaintenance completed: %s; overdue now: %s\nSensors offline now: %s',
             v_nalert, case when v_nalert > 0 then ' (' || v_alerts || ')' else '' end, v_inc, v_done, v_late, v_off),
      2000);

    insert into public.notifications (company_id, user_id, type, severity, title, body, link)
    select c.id, m.user_id, 'report.weekly', 'info',
           left(format('Weekly summary for %s, week to %s', c.name, to_char(v_today - 1, 'DD Mon')), 200),
           v_body, '/app/reports'
    from public.company_members m
    where m.company_id = c.id and m.role in ('owner', 'admin', 'warehouse_manager');

    update public.companies set weekly_summary_sent_on = v_today where id = c.id;
    v_sent := v_sent + 1;
  end loop;
  return v_sent;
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
  foreach v_job in array array['sensors', 'doors', 'maintenance', 'escalations', 'auto_incidents', 'daily_summaries', 'weekly_summaries'] loop
    begin
      v_n := case v_job
        when 'sensors' then public.sweep_sensors()
        when 'doors' then private.sweep_doors()
        when 'maintenance' then public.sweep_maintenance()
        when 'escalations' then private.sweep_escalations()
        when 'auto_incidents' then private.sweep_auto_incidents()
        when 'daily_summaries' then private.sweep_daily_summaries()
        when 'weekly_summaries' then private.sweep_weekly_summaries()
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

revoke all on function public.run_sweeps() from public, anon, authenticated;
grant execute on function public.run_sweeps() to service_role;
