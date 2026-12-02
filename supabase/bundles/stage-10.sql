-- =============================================================================
-- ColdChain OS · stage-10 database changes (generated — do not edit)
-- Paste into Supabase → SQL Editor → Run, once. Run earlier stages first.
-- =============================================================================

-- >>> 0022_automation.sql
-- =============================================================================
-- ColdChain OS · 0022_automation
-- 1. Alert delay per zone: wait N minutes of continuous excursion before
--    alerting (door openings and defrost spikes no longer page people).
-- 2. Escalation: an alert nobody acknowledged within the company's window is
--    sent again to owners and admins, by e-mail and phone.
-- 3. Phone alerts (SMS or WhatsApp) for critical alerts and escalations.
-- 4. Daily summary e-mail at 08:00 in the company's local time.
-- Nothing here switches equipment on or off.
-- =============================================================================

alter type public.notification_channel add value if not exists 'whatsapp';

alter table public.storage_zones
  add column if not exists alert_delay_minutes integer not null default 0
    check (alert_delay_minutes between 0 and 120);
comment on column public.storage_zones.alert_delay_minutes is
  'Minutes a reading must stay outside the limits before an alert is raised. 0 = alert at once.';

alter table public.companies
  add column if not exists escalation_minutes integer not null default 15
    check (escalation_minutes = 0 or escalation_minutes between 5 and 240),
  add column if not exists phone_alerts boolean not null default true,
  add column if not exists daily_summary boolean not null default true,
  add column if not exists daily_summary_sent_on date;
comment on column public.companies.escalation_minutes is 'Re-alert owners and admins if an alert is not acknowledged in this many minutes. 0 = off.';
comment on column public.companies.phone_alerts is 'Send SMS or WhatsApp for critical alerts and escalations.';

alter table public.profiles
  add column if not exists phone_alert_channel text not null default 'whatsapp'
    check (phone_alert_channel in ('off', 'sms', 'whatsapp')),
  add column if not exists daily_summary boolean not null default true;

alter table public.alerts add column if not exists escalated_at timestamptz;
create index if not exists alerts_escalation_idx on public.alerts (opened_at) where status = 'open' and escalated_at is null;

-- -----------------------------------------------------------------------------
-- Alert delay
-- -----------------------------------------------------------------------------

-- When the current run of out-of-range readings in a zone began.
create or replace function private.excursion_started_at(
  p_zone uuid, p_until timestamptz, p_metric text, p_dir text, p_limit numeric
)
returns timestamptz
language sql
stable
security definer
set search_path = ''
as $$
  with v as (
    select recorded_at,
           case p_metric when 'temp' then temperature_c else humidity_pct end as value
    from public.sensor_readings
    where zone_id = p_zone and recorded_at <= p_until and recorded_at > p_until - interval '1 day'
      and quality <> 'invalid'
  ),
  last_ok as (
    select max(recorded_at) as at from v
    where value is not null
      and not (case p_dir when 'high' then value > p_limit else value < p_limit end)
  )
  select min(v.recorded_at)
  from v, last_ok
  where v.value is not null and v.recorded_at > coalesce(last_ok.at, '-infinity'::timestamptz);
$$;

create or replace function private.should_alert(
  p_company uuid, p_dedupe text, p_zone uuid, p_until timestamptz,
  p_metric text, p_dir text, p_limit numeric, p_delay integer
)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_start timestamptz;
begin
  if coalesce(p_delay, 0) <= 0 then
    return true;
  end if;
  -- An alert is already open: keep counting it.
  if exists (select 1 from public.alerts where company_id = p_company and dedupe_key = p_dedupe and status <> 'resolved') then
    return true;
  end if;
  v_start := private.excursion_started_at(p_zone, p_until, p_metric, p_dir, p_limit);
  return v_start is not null and p_until - v_start >= make_interval(mins => p_delay);
end;
$$;

revoke all on function private.excursion_started_at(uuid, timestamptz, text, text, numeric) from public;
revoke all on function private.should_alert(uuid, text, uuid, timestamptz, text, text, numeric, integer) from public;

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

  return v_count;
end;
$$;

-- -----------------------------------------------------------------------------
-- Deliveries: e-mail and phone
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
begin
  if new.type not in ('alert.created', 'alert.escalated', 'report.daily') then
    return null;
  end if;
  select * into p from public.profiles where id = new.user_id;
  if not found then
    return null;
  end if;
  select * into c from public.companies where id = new.company_id;

  -- E-mail
  if p.email not like '%@users.invalid'
     and ((new.type = 'report.daily' and p.daily_summary) or (new.type <> 'report.daily' and p.email_alerts)) then
    insert into public.notification_deliveries (company_id, notification_id, user_id, channel, recipient, subject, body)
    values (
      new.company_id, new.id, new.user_id, 'email', p.email,
      left(case
             when new.type = 'report.daily' then ''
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
-- Escalation
-- -----------------------------------------------------------------------------
create or replace function private.sweep_escalations()
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_count integer;
begin
  with due as (
    update public.alerts a
    set escalated_at = now()
    from public.companies c
    where c.id = a.company_id
      and a.status = 'open'
      and a.escalated_at is null
      and c.escalation_minutes > 0
      and a.type not in ('maintenance_due', 'maintenance_overdue')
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
  select count(*) into v_count from due;
  return v_count;
end;
$$;

-- -----------------------------------------------------------------------------
-- Daily summary, sent once a day after 08:00 local time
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
             count(r.id) as n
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
                              trim_scale(tmin), trim_scale(tmax), trim_scale(round(tavg, 1)), n) end,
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

revoke all on function private.sweep_escalations() from public;
revoke all on function private.sweep_daily_summaries() from public;

create or replace function public.run_sweeps()
returns jsonb
language sql
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'sensors', public.sweep_sensors(),
    'maintenance', public.sweep_maintenance(),
    'escalations', private.sweep_escalations(),
    'daily_summaries', private.sweep_daily_summaries()
  );
$$;

revoke all on function public.run_sweeps() from public, anon, authenticated;
grant execute on function public.run_sweeps() to service_role;
