-- =============================================================================
-- ColdChain OS · stage-15 database changes (generated — do not edit)
-- Paste into Supabase → SQL Editor → Run, once. Run earlier stages first.
-- =============================================================================

-- >>> 0027_compliance_operations.sql
-- =============================================================================
-- ColdChain OS · 0027_compliance_operations
-- 1. Incidents: category and root-cause classification, a default owner per
--    warehouse, assignment notices, and an escalation when an open incident
--    has had no update for a set time.
-- 2. Maintenance performance: completion and on-time rates per equipment.
-- 3. Monthly compliance report e-mail on the 1st.
-- Additive only: new nullable columns or columns with defaults, new functions.
-- =============================================================================

alter type public.report_type add value if not exists 'maintenance_performance';

-- -----------------------------------------------------------------------------
-- Incidents
-- -----------------------------------------------------------------------------
alter table public.incidents
  add column if not exists category text check (category in (
    'temperature_excursion', 'humidity_excursion', 'power_failure', 'equipment_failure', 'door_left_open',
    'sensor_fault', 'water_leak', 'handling_error', 'pest_or_hygiene', 'other')),
  add column if not exists root_cause_category text check (root_cause_category in (
    'equipment', 'power_supply', 'people', 'process', 'environment', 'supplier', 'sensor_or_data', 'unknown')),
  add column if not exists assigned_at timestamptz,
  add column if not exists escalated_at timestamptz;

alter table public.warehouses add column if not exists incident_owner uuid;
do $$
begin
  if not exists (select 1 from pg_constraint where conname = 'warehouses_incident_owner_fkey') then
    alter table public.warehouses add constraint warehouses_incident_owner_fkey
      foreign key (company_id, incident_owner) references public.company_members (company_id, user_id)
      on delete set null (incident_owner);
  end if;
end $$;
comment on column public.warehouses.incident_owner is 'Assigned to new incidents in this warehouse unless someone else is chosen.';

alter table public.companies
  add column if not exists incident_escalation_hours integer not null default 24 check (incident_escalation_hours between 0 and 168),
  add column if not exists monthly_report boolean not null default true,
  add column if not exists monthly_report_sent_on date;
comment on column public.companies.incident_escalation_hours is 'Tell owners and admins when an open incident has had no update for this many hours. 0 = off.';
alter table public.profiles add column if not exists monthly_report boolean not null default true;

-- The monthly report lists each warehouse; allow a longer notice body.
do $$
declare v_name text;
begin
  select conname into v_name from pg_constraint
  where conrelid = 'public.notifications'::regclass and contype = 'c' and pg_get_constraintdef(oid) like '%char_length(body)%2000%';
  if v_name is not null then
    execute format('alter table public.notifications drop constraint %I', v_name);
  end if;
  if not exists (select 1 from pg_constraint where conname = 'notifications_body_length') then
    alter table public.notifications add constraint notifications_body_length check (char_length(body) <= 6000);
  end if;
end $$;

create index if not exists incidents_open_idx on public.incidents (company_id, updated_at)
  where status in ('open', 'under_investigation', 'action_required');

-- Default owner, and nobody without the right to act on incidents.
create or replace function private.incident_assignment()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if tg_op = 'INSERT' and new.assigned_to is null then
    select w.incident_owner into new.assigned_to from public.warehouses w where w.id = new.warehouse_id;
  end if;
  if new.assigned_to is not null
     and (tg_op = 'INSERT' or new.assigned_to is distinct from old.assigned_to) then
    if exists (select 1 from public.company_members m
               where m.company_id = new.company_id and m.user_id = new.assigned_to and m.role = 'viewer') then
      raise exception 'Viewers cannot be assigned incidents' using errcode = '22023';
    end if;
    new.assigned_at := now();
  elsif new.assigned_to is null then
    new.assigned_at := null;
  end if;
  -- Any change by a person after an escalation allows a new one later.
  if tg_op = 'UPDATE' and old.escalated_at is not null and new.escalated_at is not distinct from old.escalated_at then
    new.escalated_at := null;
  end if;
  return new;
end;
$$;
drop trigger if exists incidents_assignment on public.incidents;
create trigger incidents_assignment before insert or update on public.incidents
  for each row execute function private.incident_assignment();

create or replace function private.notify_incident_assignee()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if new.assigned_to is not null
     and (tg_op = 'INSERT' or new.assigned_to is distinct from old.assigned_to)
     and new.assigned_to is distinct from (select auth.uid()) then
    insert into public.notifications (company_id, user_id, type, severity, title, body, link)
    values (new.company_id, new.assigned_to, 'incident.assigned', new.severity,
            left('Incident assigned to you: ' || new.title, 200),
            left(coalesce(new.description, new.title), 1500),
            '/app/incidents/' || new.id);
  end if;
  return null;
end;
$$;
drop trigger if exists incidents_notify_assignee on public.incidents;
create trigger incidents_notify_assignee after insert or update of assigned_to on public.incidents
  for each row execute function private.notify_incident_assignee();

-- An open incident with no update (status change or comment) for N hours.
create or replace function private.sweep_incident_escalations()
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  i       record;
  v_count integer := 0;
begin
  for i in
    select inc.*, c.incident_escalation_hours as hours,
           greatest(inc.updated_at, coalesce((select max(u.created_at) from public.incident_updates u where u.incident_id = inc.id), inc.created_at)) as last_activity
    from public.incidents inc
    join public.companies c on c.id = inc.company_id
    where c.incident_escalation_hours > 0
      and c.status not in ('suspended', 'cancelled')
      and inc.status in ('open', 'under_investigation', 'action_required')
      and inc.escalated_at is null
      and inc.severity in ('warning', 'critical')
  loop
    continue when i.last_activity > now() - make_interval(hours => i.hours);
    insert into public.notifications (company_id, user_id, type, severity, title, body, link)
    select i.company_id, m.user_id, 'incident.escalated', i.severity,
           left(format('No update for %s hours: %s', i.hours, i.title), 200),
           format('This incident has been %s with no update since %s. Assign it, post an update, or resolve it.',
                  replace(i.status::text, '_', ' '), to_char(i.last_activity at time zone 'UTC', 'DD Mon HH24:MI "UTC"')),
           '/app/incidents/' || i.id
    from private.alert_recipients(i.company_id, i.warehouse_id, array['owner', 'admin']) as m (user_id);
    -- Set directly: the escalation is not an update by a person.
    update public.incidents set escalated_at = now() where id = i.id;
    v_count := v_count + 1;
  end loop;
  return v_count;
end;
$$;
revoke all on function private.sweep_incident_escalations() from public;

-- A status change or comment after an escalation allows a new one later.
create or replace function private.reset_incident_escalation()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  update public.incidents set escalated_at = null where id = new.incident_id and escalated_at is not null;
  return null;
end;
$$;
drop trigger if exists incident_updates_reset_escalation on public.incident_updates;
create trigger incident_updates_reset_escalation after insert on public.incident_updates
  for each row execute function private.reset_incident_escalation();

-- -----------------------------------------------------------------------------
-- Maintenance performance (caller's rights: RLS limits it to their company)
-- Tasks due in the period up to now; cancelled tasks are left out.
-- -----------------------------------------------------------------------------
create or replace function public.maintenance_performance(p_from timestamptz, p_to timestamptz, p_warehouse uuid default null)
returns table (
  equipment_id uuid, equipment_name text, warehouse_id uuid, warehouse_name text,
  due integer, completed integer, on_time integer, late integer, still_open integer,
  completion_pct numeric, on_time_pct numeric, avg_delay_hours numeric
)
language sql
stable
set search_path = ''
as $$
  select e.id, e.name, w.id, w.name,
         count(t.id)::int,
         count(t.id) filter (where t.status = 'completed')::int,
         count(t.id) filter (where t.status = 'completed' and t.completed_at <= t.due_at)::int,
         count(t.id) filter (where t.status = 'completed' and t.completed_at > t.due_at)::int,
         count(t.id) filter (where t.status in ('pending', 'in_progress'))::int,
         case when count(t.id) > 0 then round(100.0 * count(t.id) filter (where t.status = 'completed') / count(t.id), 1) end,
         case when count(t.id) filter (where t.status = 'completed') > 0
              then round(100.0 * count(t.id) filter (where t.status = 'completed' and t.completed_at <= t.due_at)
                         / count(t.id) filter (where t.status = 'completed'), 1) end,
         round((avg(extract(epoch from t.completed_at - t.due_at) / 3600.0)
                filter (where t.status = 'completed' and t.completed_at > t.due_at))::numeric, 1)
  from public.equipment e
  join public.warehouses w on w.id = e.warehouse_id
  join public.maintenance_tasks t on t.equipment_id = e.id
   and t.due_at >= p_from and t.due_at < least(p_to, now()) and t.status <> 'cancelled'
  where (p_warehouse is null or e.warehouse_id = p_warehouse)
  group by e.id, e.name, w.id, w.name
  order by 10 nulls first, w.name, e.name;
$$;
revoke all on function public.maintenance_performance(timestamptz, timestamptz, uuid) from public, anon;
grant execute on function public.maintenance_performance(timestamptz, timestamptz, uuid) to authenticated, service_role;

-- -----------------------------------------------------------------------------
-- Monthly compliance report (1st of the month, 08:00 in the first warehouse's zone)
-- -----------------------------------------------------------------------------
create or replace function private.sweep_monthly_reports(p_force boolean default false)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  c        record;
  v_tz     text;
  v_today  date;
  v_month  date;
  v_from   timestamptz;
  v_to     timestamptz;
  v_lines  text;
  v_body   text;
  v_sent   integer := 0;
begin
  for c in
    select co.* from public.companies co
    where co.monthly_report and co.status not in ('suspended', 'cancelled')
      and exists (select 1 from public.sensors s where s.company_id = co.id and s.status <> 'retired')
  loop
    select coalesce((select w.timezone from public.warehouses w
                     where w.company_id = c.id and w.archived_at is null order by w.created_at limit 1), 'UTC')
      into v_tz;
    v_today := (now() at time zone v_tz)::date;
    continue when not p_force and extract(day from v_today) <> 1;
    continue when not p_force and extract(hour from now() at time zone v_tz) < 8;
    continue when c.monthly_report_sent_on is not null and c.monthly_report_sent_on >= v_today;
    continue when not c.is_demo
      and coalesce(c.trial_ends_at, '-infinity'::timestamptz) < now()
      and not exists (select 1 from public.customer_subscriptions cs
                      where cs.company_id = c.id and cs.current_period_end > now() - interval '3 days');

    v_month := (date_trunc('month', v_today) - interval '1 month')::date;
    v_from := (v_month::timestamp) at time zone v_tz;
    v_to   := ((date_trunc('month', v_today))::timestamp) at time zone v_tz;

    select string_agg(line, E'\n\n' order by wname) into v_lines
    from (
      select w.name as wname,
        format(E'%s\n• Readings within limits: %s\n• Temperature excursions: %s (average time to acknowledge: %s)\n• Incidents: %s opened, %s resolved, %s still open\n• Maintenance: %s\n• Calibration overdue now: %s sensor(s); offline now: %s',
          w.name,
          coalesce((select trim_scale(round(100.0 * count(*) filter (where not ((z.max_temp_c is not null and r.temperature_c > z.max_temp_c)
                                                                           or (z.min_temp_c is not null and r.temperature_c < z.min_temp_c))) / nullif(count(*), 0), 2)) || '% of '
                           || count(*) || ' temperature readings'
                    from public.sensor_readings r join public.storage_zones z on z.id = r.zone_id
                    where r.warehouse_id = w.id and r.recorded_at >= v_from and r.recorded_at < v_to
                      and r.temperature_c is not null and r.quality <> 'invalid' and r.source <> 'simulated'
                    having count(*) > 0), 'no device readings'),
          (select count(*) from public.alerts a where a.warehouse_id = w.id and a.opened_at >= v_from and a.opened_at < v_to
             and a.type in ('temperature_high', 'temperature_low')),
          coalesce((select round(avg(extract(epoch from a.acknowledged_at - a.opened_at) / 60.0)) || ' min'
                    from public.alerts a where a.warehouse_id = w.id and a.opened_at >= v_from and a.opened_at < v_to
                      and a.acknowledged_at is not null), 'n/a'),
          (select count(*) from public.incidents i where i.warehouse_id = w.id and i.occurred_at >= v_from and i.occurred_at < v_to),
          (select count(*) from public.incidents i where i.warehouse_id = w.id and i.resolved_at >= v_from and i.resolved_at < v_to),
          (select count(*) from public.incidents i where i.warehouse_id = w.id and i.status in ('open', 'under_investigation', 'action_required')),
          coalesce((select format('%s of %s tasks done (%s%%), %s on time', sum(p.completed), sum(p.due),
                                  trim_scale(round(100.0 * sum(p.completed) / nullif(sum(p.due), 0), 1)), sum(p.on_time))
                    from public.maintenance_performance(v_from, v_to, w.id) p having sum(p.due) > 0), 'no tasks due'),
          (select count(*) from public.sensors s where s.warehouse_id = w.id and s.status <> 'retired' and s.calibration_due_on < current_date),
          (select count(*) from public.sensors s where s.warehouse_id = w.id and s.status = 'offline')
        ) as line
      from public.warehouses w
      where w.company_id = c.id and w.archived_at is null
      order by w.name
      limit 15
    ) t;

    v_body := left(
      format(E'Compliance report for %s, %s:\n\n', c.name, to_char(v_month, 'FMMonth YYYY')) ||
      coalesce(v_lines, 'No warehouses yet.') ||
      E'\n\nSimulated readings are not counted. Download the full compliance summary (PDF or CSV) under Reports.',
      6000);

    insert into public.notifications (company_id, user_id, type, severity, title, body, link)
    select c.id, m.user_id, 'report.monthly', 'info',
           left(format('Monthly compliance report: %s, %s', c.name, to_char(v_month, 'FMMonth YYYY')), 200),
           v_body, '/app/reports'
    from public.company_members m
    where m.company_id = c.id and m.role in ('owner', 'admin', 'warehouse_manager');

    update public.companies set monthly_report_sent_on = v_today where id = c.id;
    v_sent := v_sent + 1;
  end loop;
  return v_sent;
end;
$$;
revoke all on function private.sweep_monthly_reports(boolean) from public;

-- -----------------------------------------------------------------------------
-- E-mail for the new notice types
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
  if new.type not in ('alert.created', 'alert.escalated', 'incident.created', 'incident.assigned', 'incident.escalated',
                      'report.daily', 'report.weekly', 'report.monthly') then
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
              when 'report.monthly' then p.monthly_report
              else p.email_alerts end;

  if v_mail and p.email not like '%@users.invalid' then
    insert into public.notification_deliveries (company_id, notification_id, user_id, channel, recipient, subject, body)
    values (
      new.company_id, new.id, new.user_id, 'email', p.email,
      left(case
             when new.type in ('report.daily', 'report.weekly', 'report.monthly', 'incident.created', 'incident.assigned') then ''
             when new.type = 'incident.escalated' then '[Incident needs attention] '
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
  foreach v_job in array array['sensors', 'doors', 'maintenance', 'escalations', 'auto_incidents', 'daily_summaries', 'weekly_summaries', 'monthly_reports', 'calibrations', 'incident_escalations', 'health'] loop
    begin
      v_n := case v_job
        when 'sensors' then public.sweep_sensors()
        when 'doors' then private.sweep_doors()
        when 'maintenance' then public.sweep_maintenance()
        when 'escalations' then private.sweep_escalations()
        when 'auto_incidents' then private.sweep_auto_incidents()
        when 'daily_summaries' then private.sweep_daily_summaries()
        when 'weekly_summaries' then private.sweep_weekly_summaries()
        when 'monthly_reports' then private.sweep_monthly_reports()
        when 'calibrations' then private.sweep_calibrations()
        when 'incident_escalations' then private.sweep_incident_escalations()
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
