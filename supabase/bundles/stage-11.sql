-- =============================================================================
-- ColdChain OS · stage-11 database changes (generated — do not edit)
-- Paste into Supabase → SQL Editor → Run, once. Run earlier stages first.
-- =============================================================================

-- >>> 0023_automation_more.sql
-- =============================================================================
-- ColdChain OS · 0023_automation_more
-- Builds on 0022 without replacing its behaviour:
-- 1. Second escalation level (whole team) after the first (owners and admins).
-- 2. Automatic incident for a critical alert left unresolved.
-- 3. Early warnings from the trend of recent readings, resolved automatically
--    when the trend reverses or the real limit alert takes over.
-- 4. Maintenance reminders before the due date; maintenance alerts resolve
--    themselves once the task is completed or cancelled.
-- 5. Weekly summary e-mail (Monday 08:00 local time).
-- 6. Every automation run is logged with timestamps, status and errors, and a
--    failing job no longer stops the others.
-- Readings are never generated here; simulated readings are labelled.
-- Nothing here sends commands to equipment.
-- =============================================================================

alter type public.alert_type add value if not exists 'trend_warning';

alter table public.companies
  add column if not exists escalation_level2_minutes integer not null default 60
    check (escalation_level2_minutes = 0 or escalation_level2_minutes between 10 and 720),
  add column if not exists auto_incident_minutes integer not null default 30
    check (auto_incident_minutes = 0 or auto_incident_minutes between 5 and 1440),
  add column if not exists trend_warnings boolean not null default true,
  add column if not exists maintenance_reminder_days integer not null default 2
    check (maintenance_reminder_days between 0 and 30),
  add column if not exists weekly_summary boolean not null default true,
  add column if not exists weekly_summary_sent_on date;
comment on column public.companies.escalation_level2_minutes is 'Minutes after opening when an unacknowledged alert goes to the whole team (level 2). 0 = off.';
comment on column public.companies.auto_incident_minutes is 'Open an incident automatically for a critical alert still unresolved after this many minutes. 0 = off.';

alter table public.profiles add column if not exists weekly_summary boolean not null default true;

alter table public.alerts add column if not exists escalation_level smallint not null default 0
  check (escalation_level between 0 and 2);
update public.alerts set escalation_level = 1 where escalated_at is not null and escalation_level = 0;

alter table public.incidents add column if not exists created_automatically boolean not null default false;

-- -----------------------------------------------------------------------------
-- Automation log
-- -----------------------------------------------------------------------------
create table if not exists public.automation_runs (
  id          bigint generated always as identity primary key,
  job         text not null check (job ~ '^[a-z_]{2,40}$'),
  started_at  timestamptz not null,
  finished_at timestamptz not null,
  status      text not null check (status in ('ok', 'error')),
  result      jsonb not null default '{}'::jsonb,
  error       text check (char_length(error) <= 4000)
);
comment on table public.automation_runs is 'One row per scheduled automation run: what ran, when, how long, and any error.';
create index if not exists automation_runs_started_idx on public.automation_runs (started_at desc);
create index if not exists automation_runs_errors_idx on public.automation_runs (started_at desc) where status = 'error';

alter table public.automation_runs enable row level security;
revoke all on public.automation_runs from anon, authenticated;
grant select on public.automation_runs to authenticated;
grant all on public.automation_runs to service_role;
drop policy if exists automation_runs_select on public.automation_runs;
create policy automation_runs_select on public.automation_runs for select to authenticated
  using ((select private.is_platform_admin()));

-- -----------------------------------------------------------------------------
-- Early warnings from trends
-- -----------------------------------------------------------------------------
create or replace function private.check_trends(p_reading_id bigint)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  r        public.sensor_readings%rowtype;
  z        public.storage_zones%rowtype;
  c        public.companies%rowtype;
  m        record;
  v_prefix text;
  v_now    numeric;
  v_limit  numeric;
  v_slope  numeric;   -- units per minute
  v_n      integer;
  v_span   numeric;   -- minutes covered by the window
  v_change numeric;
  v_eta    numeric;
  v_key    text;
  v_count  integer := 0;
begin
  select * into r from public.sensor_readings where id = p_reading_id;
  if not found or r.zone_id is null or r.quality = 'invalid' then
    return 0;
  end if;
  select * into z from public.storage_zones where id = r.zone_id;
  select * into c from public.companies where id = r.company_id;
  if z.archived_at is not null or not c.trend_warnings then
    return 0;
  end if;
  v_prefix := case when r.source = 'simulated' then 'Simulated: ' else '' end;

  for m in
    select * from (values
      ('temp', 'high', r.temperature_c, z.max_temp_c,       0.5::numeric, '°C'),
      ('temp', 'low',  r.temperature_c, z.min_temp_c,       0.5::numeric, '°C'),
      ('hum',  'high', r.humidity_pct,  z.max_humidity_pct, 2.0::numeric, '%RH'),
      ('hum',  'low',  r.humidity_pct,  z.min_humidity_pct, 2.0::numeric, '%RH')
    ) as t (metric, dir, value, lim, min_change, unit)
    where t.value is not null and t.lim is not null
  loop
    v_key := format('zone:%s:trend:%s:%s', z.id, m.metric, m.dir);
    v_now := m.value;
    v_limit := m.lim;

    -- Past the limit: the real alert takes over.
    if (m.dir = 'high' and v_now > v_limit) or (m.dir = 'low' and v_now < v_limit) then
      update public.alerts set status = 'resolved', resolution_notes = 'Resolved automatically: the limit was crossed; see the limit alert.'
      where company_id = r.company_id and dedupe_key = v_key and status <> 'resolved';
      continue;
    end if;

    select regr_slope(case m.metric when 'temp' then x.temperature_c else x.humidity_pct end,
                      extract(epoch from x.recorded_at) / 60.0),
           count(case m.metric when 'temp' then x.temperature_c else x.humidity_pct end),
           extract(epoch from max(x.recorded_at) - min(x.recorded_at)) / 60.0
      into v_slope, v_n, v_span
    from public.sensor_readings x
    where x.zone_id = z.id and x.quality <> 'invalid'
      and x.recorded_at between r.recorded_at - interval '60 minutes' and r.recorded_at;

    v_change := coalesce(v_slope * v_span, 0);
    v_eta := case
      when v_slope is null or v_slope = 0 then null
      when m.dir = 'high' and v_slope > 0 then (v_limit - v_now) / v_slope
      when m.dir = 'low' and v_slope < 0 then (v_limit - v_now) / v_slope
      else null end;

    if v_n >= 4 and v_span >= 20 and abs(v_change) >= m.min_change and v_eta is not null and v_eta <= 60 then
      perform private.raise_alert(
        r.company_id, r.warehouse_id, z.id, r.sensor_id, 'trend_warning', 'warning', v_key,
        format('%s%s heading %s %s %s', v_prefix, z.name, case m.dir when 'high' then 'above' else 'below' end, trim_scale(v_limit), m.unit),
        format('%s %s %s in the last %s minutes (now %s %s). At this rate it passes the %s %s limit in about %s minutes. Check doors, defrost and the refrigeration unit. Early warning based on %s actual readings.',
               case when v_change > 0 then 'Rose' else 'Fell' end, trim_scale(round(abs(v_change), 1)), m.unit, round(v_span),
               trim_scale(v_now), m.unit, trim_scale(v_limit), m.unit, greatest(round(v_eta), 1),
               v_n),
        r.id, v_now, v_limit);
      v_count := v_count + 1;
    elsif v_eta is null or v_eta > 120 then
      update public.alerts set status = 'resolved', resolution_notes = 'Resolved automatically: the trend reversed.'
      where company_id = r.company_id and dedupe_key = v_key and status <> 'resolved';
    end if;
  end loop;
  return v_count;
end;
$$;

revoke all on function private.check_trends(bigint) from public;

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

  return v_count;
end;
$$;

-- -----------------------------------------------------------------------------
-- Escalation in two levels
-- -----------------------------------------------------------------------------
create or replace function private.sweep_escalations()
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_one integer;
  v_two integer;
begin
  -- Level 1: owners and admins
  with due as (
    update public.alerts a
    set escalated_at = now(), escalation_level = 1
    from public.companies c
    where c.id = a.company_id
      and a.status = 'open'
      and a.escalation_level = 0
      and c.escalation_minutes > 0
      and a.type not in ('maintenance_due', 'maintenance_overdue', 'trend_warning')
      and a.opened_at <= now() - make_interval(mins => c.escalation_minutes)
    returning a.id, a.company_id, a.severity, a.title, a.message, c.escalation_minutes
  ),
  sent as (
    insert into public.notifications (company_id, user_id, type, severity, title, body, link)
    select d.company_id, m.user_id, 'alert.escalated', d.severity,
           left('Not acknowledged: ' || d.title, 200),
           left(format('Open for %s minutes and nobody has acknowledged it. ', d.escalation_minutes) || coalesce(d.message, ''), 2000),
           '/app/alerts/' || d.id
    from due d
    join public.company_members m on m.company_id = d.company_id and m.role in ('owner', 'admin')
    returning 1
  )
  select count(*) into v_one from due;

  -- Level 2: everyone on the team except viewers
  with due as (
    update public.alerts a
    set escalation_level = 2
    from public.companies c
    where c.id = a.company_id
      and a.status = 'open'
      and a.escalation_level = 1
      and c.escalation_level2_minutes > c.escalation_minutes
      and a.opened_at <= now() - make_interval(mins => c.escalation_level2_minutes)
    returning a.id, a.company_id, a.severity, a.title, a.message, c.escalation_level2_minutes
  ),
  sent as (
    insert into public.notifications (company_id, user_id, type, severity, title, body, link)
    select d.company_id, m.user_id, 'alert.escalated', d.severity,
           left('Still not acknowledged: ' || d.title, 200),
           left(format('Open for %s minutes. Owners and admins were alerted and nobody has acknowledged it yet. ', d.escalation_level2_minutes) || coalesce(d.message, ''), 2000),
           '/app/alerts/' || d.id
    from due d
    join public.company_members m on m.company_id = d.company_id and m.role <> 'viewer'
    returning 1
  )
  select count(*) into v_two from due;

  return v_one + v_two;
end;
$$;

-- -----------------------------------------------------------------------------
-- Automatic incidents
-- -----------------------------------------------------------------------------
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
      and al.type in ('temperature_high', 'temperature_low', 'humidity_high', 'humidity_low', 'sensor_offline', 'missing_readings')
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

-- -----------------------------------------------------------------------------
-- Maintenance: reminders before the due date, overdue alerts, tidy-up
-- -----------------------------------------------------------------------------
create or replace function public.sweep_maintenance()
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  rec     record;
  v_count integer := 0;
begin
  -- Reminders before the due date
  for rec in
    select t.*, e.name as equipment_name, c.maintenance_reminder_days
    from public.maintenance_tasks t
    join public.equipment e on e.id = t.equipment_id
    join public.companies c on c.id = t.company_id
    where t.status in ('pending', 'in_progress')
      and c.maintenance_reminder_days > 0
      and t.due_at >= now()
      and t.due_at <= now() + make_interval(days => c.maintenance_reminder_days)
      and c.status not in ('suspended', 'cancelled')
      and not exists (
        select 1 from public.alerts a
        where a.company_id = t.company_id and a.dedupe_key = 'task:' || t.id || ':due'
      )
  loop
    perform private.raise_alert(
      rec.company_id, rec.warehouse_id, null, null, 'maintenance_due', 'info',
      'task:' || rec.id || ':due',
      format('Maintenance due soon: %s', rec.title),
      format('%s is due on %s UTC.', rec.equipment_name, to_char(rec.due_at at time zone 'UTC', 'YYYY-MM-DD HH24:MI')),
      null, null, null);
    v_count := v_count + 1;
  end loop;

  -- Overdue (unchanged)
  for rec in
    select t.*, e.name as equipment_name
    from public.maintenance_tasks t
    join public.equipment e on e.id = t.equipment_id
    join public.companies c on c.id = t.company_id
    where t.status in ('pending', 'in_progress')
      and t.due_at < now()
      and c.status not in ('suspended', 'cancelled')
      and not exists (
        select 1 from public.alerts a
        where a.company_id = t.company_id and a.dedupe_key = 'task:' || t.id || ':overdue'
      )
  loop
    perform private.raise_alert(
      rec.company_id, rec.warehouse_id, null, null, 'maintenance_overdue', 'warning',
      'task:' || rec.id || ':overdue',
      format('Maintenance overdue: %s', rec.title),
      format('%s was due on %s UTC.', rec.equipment_name, to_char(rec.due_at at time zone 'UTC', 'YYYY-MM-DD HH24:MI')),
      null, null, null);
    v_count := v_count + 1;
  end loop;

  -- Task finished: its reminders resolve themselves
  update public.alerts a
  set status = 'resolved',
      resolution_notes = 'Resolved automatically: the maintenance task was ' || t.status || '.'
  from public.maintenance_tasks t
  where a.status <> 'resolved'
    and a.type in ('maintenance_due', 'maintenance_overdue')
    and a.company_id = t.company_id
    and a.dedupe_key in ('task:' || t.id || ':due', 'task:' || t.id || ':overdue')
    and t.status in ('completed', 'cancelled');

  return v_count;
end;
$$;

-- -----------------------------------------------------------------------------
-- Daily summary (now marks simulated readings) and weekly summary
-- -----------------------------------------------------------------------------
create or replace function private.sweep_daily_summaries()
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
  v_alerts integer;
  v_crit   integer;
  v_open   integer;
  v_off    integer;
  v_body   text;
  v_sent   integer := 0;
begin
  for c in
    select co.*
    from public.companies co
    where co.daily_summary
      and co.status not in ('suspended', 'cancelled')
      and exists (select 1 from public.sensors s where s.company_id = co.id and s.status <> 'retired')
  loop
    select coalesce((select w.timezone from public.warehouses w
                     where w.company_id = c.id and w.archived_at is null order by w.created_at limit 1), 'UTC')
      into v_tz;
    v_today := (now() at time zone v_tz)::date;
    continue when extract(hour from now() at time zone v_tz) < 8;
    continue when c.daily_summary_sent_on is not null and c.daily_summary_sent_on >= v_today;
    -- Skip companies whose trial and paid period have both ended.
    continue when not c.is_demo
      and coalesce(c.trial_ends_at, '-infinity'::timestamptz) < now()
      and not exists (select 1 from public.customer_subscriptions cs
                      where cs.company_id = c.id and cs.current_period_end > now() - interval '3 days');

    v_from := ((v_today - 1)::timestamp) at time zone v_tz;
    v_to   := (v_today::timestamp) at time zone v_tz;

    with z as (
      select w.name as wname, sz.name as zname,
             min(r.temperature_c) as tmin, max(r.temperature_c) as tmax, avg(r.temperature_c) as tavg,
             count(r.id) as n, count(r.id) filter (where r.source = 'simulated') as nsim
      from public.storage_zones sz
      join public.warehouses w on w.id = sz.warehouse_id
      left join public.sensor_readings r
        on r.zone_id = sz.id and r.recorded_at >= v_from and r.recorded_at < v_to and r.quality <> 'invalid'
      where sz.company_id = c.id and sz.archived_at is null and w.archived_at is null
      group by w.name, sz.name
      order by w.name, sz.name
    ),
    numbered as (select z.*, row_number() over () as rn, count(*) over () as total from z)
    select string_agg(
             '• ' || wname || ' / ' || zname || ': ' ||
             case when n = 0 or tmin is null then 'no readings'
                  else format('min %s °C, max %s °C, average %s °C (%s readings)',
                              trim_scale(tmin), trim_scale(tmax), trim_scale(round(tavg, 1)), n)
                  || case when nsim > 0 then format(', of which %s simulated', nsim) else '' end end,
             E'\n' order by rn) filter (where rn <= 20),
           greatest(max(total) - 20, 0)
      into v_lines, v_more
    from numbered;

    select count(*), count(*) filter (where severity = 'critical')
      into v_alerts, v_crit
    from public.alerts where company_id = c.id and opened_at >= v_from and opened_at < v_to;
    select count(*) into v_open from public.alerts where company_id = c.id and status <> 'resolved';
    select count(*) into v_off from public.sensors where company_id = c.id and status = 'offline';

    v_body := left(
      format(E'Yesterday (%s) at %s:\n\n', to_char(v_today - 1, 'DD Mon YYYY'), c.name) ||
      coalesce(v_lines, 'No zones set up yet.') ||
      case when coalesce(v_more, 0) > 0 then format(E'\n• and %s more zones', v_more) else '' end ||
      format(E'\n\nAlerts raised: %s (%s critical)\nOpen alerts now: %s\nSensors offline now: %s',
             v_alerts, v_crit, v_open, v_off),
      2000);

    insert into public.notifications (company_id, user_id, type, severity, title, body, link)
    select c.id, m.user_id, 'report.daily', 'info',
           left(format('Daily summary for %s, %s', c.name, to_char(v_today - 1, 'DD Mon')), 200),
           v_body, '/app/reports'
    from public.company_members m
    where m.company_id = c.id and m.role in ('owner', 'admin', 'warehouse_manager');

    update public.companies set daily_summary_sent_on = v_today where id = c.id;
    v_sent := v_sent + 1;
  end loop;
  return v_sent;
end;
$$;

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
               when 'maintenance_overdue' then 'Maintenance overdue' else type::text end as label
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

-- -----------------------------------------------------------------------------
-- E-mail and phone for the new notification types
-- -----------------------------------------------------------------------------
create or replace function private.queue_notification_email()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  p       public.profiles%rowtype;
  c       public.companies%rowtype;
  v_phone text;
  v_mail  boolean;
begin
  if new.type not in ('alert.created', 'alert.escalated', 'incident.created', 'report.daily', 'report.weekly') then
    return null;
  end if;
  select * into p from public.profiles where id = new.user_id;
  if not found then
    return null;
  end if;
  select * into c from public.companies where id = new.company_id;

  v_mail := case new.type
              when 'report.daily' then p.daily_summary
              when 'report.weekly' then p.weekly_summary
              else p.email_alerts end;

  if v_mail and p.email not like '%@users.invalid' then
    insert into public.notification_deliveries (company_id, notification_id, user_id, channel, recipient, subject, body)
    values (
      new.company_id, new.id, new.user_id, 'email', p.email,
      left(case
             when new.type in ('report.daily', 'report.weekly', 'incident.created') then ''
             when new.type = 'alert.escalated' then '[Not acknowledged] '
             when new.severity = 'critical' then '[Critical] '
             when new.severity = 'warning' then '[Warning] '
             else '' end || new.title, 200),
      coalesce(new.body, new.title) || E'\n\n' || coalesce(new.link, '/app/alerts')
    );
  end if;

  -- Phone: critical alerts and escalations only
  v_phone := regexp_replace(coalesce(p.phone, ''), '[^0-9+]', '', 'g');
  if c.phone_alerts and p.phone_alert_channel <> 'off' and v_phone ~ '^\+[1-9][0-9]{7,14}$'
     and ((new.type = 'alert.created' and new.severity = 'critical') or new.type = 'alert.escalated') then
    insert into public.notification_deliveries (company_id, notification_id, user_id, channel, recipient, subject, body)
    values (
      new.company_id, new.id, new.user_id, p.phone_alert_channel::public.notification_channel, v_phone,
      left(case when new.type = 'alert.escalated' then 'Not acknowledged: ' else 'Critical: ' end || new.title, 200),
      coalesce(new.link, '/app/alerts')
    );
  end if;
  return null;
end;
$$;

-- -----------------------------------------------------------------------------
-- Scheduler entry points, each job isolated and logged
-- -----------------------------------------------------------------------------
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
  foreach v_job in array array['sensors', 'maintenance', 'escalations', 'auto_incidents', 'daily_summaries', 'weekly_summaries'] loop
    begin
      v_n := case v_job
        when 'sensors' then public.sweep_sensors()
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

create or replace function public.run_housekeeping()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_started    timestamptz := clock_timestamp();
  v_rolled     integer;
  v_deliveries integer;
  v_runs       integer;
  v_out        jsonb;
begin
  v_rolled := private.roll_up_old_readings();

  with gone as (
    delete from public.notification_deliveries
    where status <> 'pending' and created_at < now() - interval '90 days'
    returning 1
  )
  select count(*) into v_deliveries from gone;

  with gone as (
    delete from public.automation_runs where started_at < now() - interval '30 days' returning 1
  )
  select count(*) into v_runs from gone;

  v_out := jsonb_build_object('readings_rolled_up', v_rolled, 'deliveries_pruned', v_deliveries, 'runs_pruned', v_runs);
  insert into public.automation_runs (job, started_at, finished_at, status, result)
  values ('housekeeping', v_started, clock_timestamp(), 'ok', v_out);
  return v_out;
exception when others then
  insert into public.automation_runs (job, started_at, finished_at, status, error)
  values ('housekeeping', v_started, clock_timestamp(), 'error', left(sqlerrm, 4000));
  return jsonb_build_object('error', sqlerrm);
end;
$$;

revoke all on function public.run_housekeeping() from public, anon, authenticated;
grant execute on function public.run_housekeeping() to service_role;

revoke all on function private.sweep_auto_incidents() from public;
revoke all on function private.sweep_weekly_summaries(boolean) from public;
