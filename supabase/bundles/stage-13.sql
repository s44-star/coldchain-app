-- =============================================================================
-- ColdChain OS · stage-13 database changes (generated — do not edit)
-- Paste into Supabase → SQL Editor → Run, once. Run earlier stages first.
-- =============================================================================

-- >>> 0025_reliability_routing.sql
-- =============================================================================
-- ColdChain OS · 0025_reliability_routing
-- 1. Warehouse-wise alert routing (opt-in per company): owners and admins see
--    everything; managers and operators get alerts only for the warehouses
--    they manage or are on the alert team of. Per-warehouse escalation times.
-- 2. Company rule requiring two-step sign-in for owners and admins.
-- 3. Automation health: checks for stopped, failing or slow jobs, a stuck
--    delivery queue and failed pg_net calls; history kept for super admins.
--    The public health endpoint and e-mails to super admins are in the app.
-- Existing behaviour is unchanged until a company switches routing on.
-- =============================================================================

-- -----------------------------------------------------------------------------
-- Routing
-- -----------------------------------------------------------------------------
alter table public.companies
  add column if not exists route_alerts_by_warehouse boolean not null default false;
comment on column public.companies.route_alerts_by_warehouse is
  'When on, managers and operators receive alerts only for warehouses they manage or are on the alert team of. Owners and admins always receive all.';

alter table public.warehouses
  add column if not exists escalation_minutes integer
    check (escalation_minutes is null or escalation_minutes = 0 or escalation_minutes between 5 and 240),
  add column if not exists escalation_level2_minutes integer
    check (escalation_level2_minutes is null or escalation_level2_minutes = 0 or escalation_level2_minutes between 10 and 720);
comment on column public.warehouses.escalation_minutes is 'Overrides the company escalation time for this warehouse. Empty = company setting.';

create table if not exists public.warehouse_alert_recipients (
  id           uuid primary key default gen_random_uuid(),
  company_id   uuid not null,
  warehouse_id uuid not null,
  user_id      uuid not null,
  created_by   uuid references public.profiles (id) on delete set null,
  created_at   timestamptz not null default now(),
  unique (warehouse_id, user_id),
  foreign key (warehouse_id, company_id) references public.warehouses (id, company_id) on delete cascade,
  foreign key (company_id, user_id) references public.company_members (company_id, user_id) on delete cascade
);
comment on table public.warehouse_alert_recipients is 'The alert team of a warehouse (used when the company routes alerts by warehouse).';
create index if not exists warehouse_alert_recipients_user_idx on public.warehouse_alert_recipients (company_id, user_id);

alter table public.warehouse_alert_recipients enable row level security;
revoke all on public.warehouse_alert_recipients from anon;
grant select, insert, delete on public.warehouse_alert_recipients to authenticated;
grant all on public.warehouse_alert_recipients to service_role;

drop policy if exists warehouse_alert_recipients_select on public.warehouse_alert_recipients;
create policy warehouse_alert_recipients_select on public.warehouse_alert_recipients for select to authenticated
  using (company_id in (select private.member_company_ids()) or (select private.is_platform_admin()));
drop policy if exists warehouse_alert_recipients_insert on public.warehouse_alert_recipients;
create policy warehouse_alert_recipients_insert on public.warehouse_alert_recipients for insert to authenticated
  with check (private.has_company_role(company_id, array['owner', 'admin']::public.member_role[]));
drop policy if exists warehouse_alert_recipients_delete on public.warehouse_alert_recipients;
create policy warehouse_alert_recipients_delete on public.warehouse_alert_recipients for delete to authenticated
  using (private.has_company_role(company_id, array['owner', 'admin']::public.member_role[]));

drop trigger if exists warehouse_alert_recipients_stamp_actor on public.warehouse_alert_recipients;
create trigger warehouse_alert_recipients_stamp_actor before insert on public.warehouse_alert_recipients
  for each row execute function private.stamp_actor('created_by');
drop trigger if exists warehouse_alert_recipients_audit on public.warehouse_alert_recipients;
create trigger warehouse_alert_recipients_audit after insert or update or delete on public.warehouse_alert_recipients
  for each row execute function private.audit_row();

-- Viewers never receive alerts, so they cannot join an alert team.
create or replace function private.warehouse_alert_recipients_check_role()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if exists (select 1 from public.company_members where company_id = new.company_id and user_id = new.user_id and role = 'viewer') then
    raise exception 'Viewers cannot receive alerts' using errcode = '23514';
  end if;
  return new;
end;
$$;
drop trigger if exists warehouse_alert_recipients_check_role on public.warehouse_alert_recipients;
create trigger warehouse_alert_recipients_check_role before insert on public.warehouse_alert_recipients
  for each row execute function private.warehouse_alert_recipients_check_role();

-- Who receives an alert for a warehouse.
create or replace function private.alert_recipients(p_company uuid, p_warehouse uuid, p_roles text[])
returns table (user_id uuid)
language sql
stable
security definer
set search_path = ''
as $$
  select m.user_id
  from public.company_members m
  join public.companies c on c.id = m.company_id
  where m.company_id = p_company
    and m.role::text = any (p_roles)
    and (
      not c.route_alerts_by_warehouse
      or p_warehouse is null
      or m.role in ('owner', 'admin')
      or exists (select 1 from public.warehouse_alert_recipients r where r.warehouse_id = p_warehouse and r.user_id = m.user_id)
      or exists (select 1 from public.warehouse_assignments a where a.warehouse_id = p_warehouse and a.user_id = m.user_id)
    );
$$;
revoke all on function private.alert_recipients(uuid, uuid, text[]) from public;

create or replace function private.raise_alert(
  p_company_id   uuid,
  p_warehouse_id uuid,
  p_zone_id      uuid,
  p_sensor_id    uuid,
  p_type         public.alert_type,
  p_severity     public.alert_severity,
  p_dedupe_key   text,
  p_title        text,
  p_message      text,
  p_reading_id   bigint,
  p_observed     numeric,
  p_threshold    numeric
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_alert public.alerts%rowtype;
begin
  select * into v_alert
  from public.alerts
  where company_id = p_company_id and dedupe_key = p_dedupe_key and status <> 'resolved'
  for update;

  if found then
    update public.alerts
    set trigger_count     = trigger_count + 1,
        last_triggered_at = now(),
        reading_id        = coalesce(p_reading_id, reading_id),
        observed_value    = coalesce(p_observed, observed_value),
        -- escalate, never downgrade
        severity = case when p_severity = 'critical' then 'critical'::public.alert_severity else severity end
    where id = v_alert.id;
    return v_alert.id;
  end if;

  insert into public.alerts (
    company_id, warehouse_id, zone_id, sensor_id, type, severity, dedupe_key, title, message,
    reading_id, observed_value, threshold_value
  ) values (
    p_company_id, p_warehouse_id, p_zone_id, p_sensor_id, p_type, p_severity, p_dedupe_key,
    left(p_title, 200), left(p_message, 2000), p_reading_id, p_observed, p_threshold
  )
  returning * into v_alert;

  insert into public.notifications (company_id, user_id, type, severity, title, body, link)
  select p_company_id, m.user_id, 'alert.created', p_severity, left(p_title, 200), left(p_message, 2000),
         '/app/alerts/' || v_alert.id
  from private.alert_recipients(p_company_id, p_warehouse_id, array['owner', 'admin', 'warehouse_manager', 'operator']) as m (user_id);

  return v_alert.id;
end;
$$;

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
    from public.companies c, public.warehouses w
    where c.id = a.company_id and w.id = a.warehouse_id
      and a.status = 'open'
      and a.escalation_level = 0
      and coalesce(w.escalation_minutes, c.escalation_minutes) > 0
      and a.type not in ('maintenance_due', 'maintenance_overdue', 'trend_warning')
      and a.opened_at <= now() - make_interval(mins => coalesce(w.escalation_minutes, c.escalation_minutes))
    returning a.id, a.company_id, a.warehouse_id, a.severity, a.title, a.message, coalesce(w.escalation_minutes, c.escalation_minutes) as escalation_minutes
  ),
  sent as (
    insert into public.notifications (company_id, user_id, type, severity, title, body, link)
    select d.company_id, m.user_id, 'alert.escalated', d.severity,
           left('Not acknowledged: ' || d.title, 200),
           left(format('Open for %s minutes and nobody has acknowledged it. ', d.escalation_minutes) || coalesce(d.message, ''), 2000),
           '/app/alerts/' || d.id
    from due d
    cross join lateral private.alert_recipients(d.company_id, d.warehouse_id, array['owner', 'admin']) as m (user_id)
    returning 1
  )
  select count(*) into v_one from due;

  -- Level 2: everyone on the team except viewers
  with due as (
    update public.alerts a
    set escalation_level = 2
    from public.companies c, public.warehouses w
    where c.id = a.company_id and w.id = a.warehouse_id
      and a.status = 'open'
      and a.escalation_level = 1
      and coalesce(w.escalation_level2_minutes, c.escalation_level2_minutes) > coalesce(w.escalation_minutes, c.escalation_minutes)
      and a.opened_at <= now() - make_interval(mins => coalesce(w.escalation_level2_minutes, c.escalation_level2_minutes))
    returning a.id, a.company_id, a.warehouse_id, a.severity, a.title, a.message,
              coalesce(w.escalation_level2_minutes, c.escalation_level2_minutes) as escalation_level2_minutes
  ),
  sent as (
    insert into public.notifications (company_id, user_id, type, severity, title, body, link)
    select d.company_id, m.user_id, 'alert.escalated', d.severity,
           left('Still not acknowledged: ' || d.title, 200),
           left(format('Open for %s minutes. Owners and admins were alerted and nobody has acknowledged it yet. ', d.escalation_level2_minutes) || coalesce(d.message, ''), 2000),
           '/app/alerts/' || d.id
    from due d
    cross join lateral private.alert_recipients(d.company_id, d.warehouse_id, array['owner', 'admin', 'warehouse_manager', 'operator']) as m (user_id)
    returning 1
  )
  select count(*) into v_two from due;

  return v_one + v_two;
end;
$$;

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
    from private.alert_recipients(a.company_id, a.warehouse_id, array['owner', 'admin', 'warehouse_manager']) as m (user_id);

    v_count := v_count + 1;
  end loop;
  return v_count;
end;
$$;

-- -----------------------------------------------------------------------------
-- Security: company rule for two-step sign-in (enforced in the app)
-- -----------------------------------------------------------------------------
alter table public.companies add column if not exists require_mfa_for_admins boolean not null default false;
comment on column public.companies.require_mfa_for_admins is 'Owners and admins must use two-step (TOTP) sign-in.';

-- -----------------------------------------------------------------------------
-- Automation health
-- -----------------------------------------------------------------------------
create table if not exists public.automation_health_events (
  id          bigint generated always as identity primary key,
  check_name  text not null check (check_name ~ '^[a-z_]{2,40}$'),
  status      text not null check (status in ('failing', 'recovered')),
  details     text check (char_length(details) <= 2000),
  detected_at timestamptz not null default now(),
  notified_at timestamptz
);
comment on table public.automation_health_events is 'When an automation health check started failing or recovered, and when super admins were e-mailed.';
create index if not exists automation_health_events_idx on public.automation_health_events (check_name, detected_at desc);

alter table public.automation_health_events enable row level security;
revoke all on public.automation_health_events from anon, authenticated;
grant select on public.automation_health_events to authenticated;
grant all on public.automation_health_events to service_role;
drop policy if exists automation_health_events_select on public.automation_health_events;
create policy automation_health_events_select on public.automation_health_events for select to authenticated
  using ((select private.is_platform_admin()));

-- Current state of every check: [{check, ok, details}]
create or replace function public.automation_health()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_last       timestamptz;
  v_house      timestamptz;
  v_fail3      boolean;
  v_slow       boolean;
  v_stuck      integer;
  v_net_fail   integer := 0;
  v_net_total  integer := 0;
  v_checks     jsonb := '[]'::jsonb;
begin
  select max(started_at) into v_last from public.automation_runs where job = 'sweeps';
  select max(started_at) into v_house from public.automation_runs where job = 'housekeeping';
  select coalesce(bool_and(status = 'error'), false) and count(*) = 3 into v_fail3
    from (select status from public.automation_runs where job = 'sweeps' order by started_at desc limit 3) s;
  select coalesce(bool_and(finished_at - started_at > interval '60 seconds'), false) and count(*) = 3 into v_slow
    from (select started_at, finished_at from public.automation_runs where job = 'sweeps' order by started_at desc limit 3) s;
  select count(*) into v_stuck from public.notification_deliveries
    where status = 'pending' and scheduled_at < now() - interval '10 minutes' and created_at > now() - interval '1 day';

  if to_regclass('net._http_response') is not null then
    execute $q$ select count(*) filter (where timed_out or error_msg is not null or status_code is null or status_code >= 400), count(*)
                from net._http_response where created > now() - interval '1 hour' $q$
      into v_net_fail, v_net_total;
  end if;

  v_checks := jsonb_build_array(
    jsonb_build_object('check', 'scheduler', 'ok', v_last is not null and v_last > now() - interval '15 minutes',
      'details', case when v_last is null then 'No 5-minute check has run yet. Is pg_cron enabled and the coldchain-sweeps job scheduled?'
                      else 'Last 5-minute check at ' || to_char(v_last at time zone 'UTC', 'YYYY-MM-DD HH24:MI') || ' UTC.' end),
    jsonb_build_object('check', 'job_failures', 'ok', not v_fail3,
      'details', case when v_fail3 then 'The last three 5-minute checks failed. See the automation log.' else 'Recent checks succeeded.' end),
    jsonb_build_object('check', 'job_duration', 'ok', not v_slow,
      'details', case when v_slow then 'The last three checks each took over a minute.' else 'Checks finish quickly.' end),
    jsonb_build_object('check', 'nightly_cleanup', 'ok', v_house is null or v_house > now() - interval '26 hours',
      'details', case when v_house is null then 'Not run yet.' else 'Last run ' || to_char(v_house at time zone 'UTC', 'YYYY-MM-DD HH24:MI') || ' UTC.' end),
    jsonb_build_object('check', 'delivery_queue', 'ok', v_stuck = 0,
      'details', case when v_stuck = 0 then 'No messages waiting too long.' else v_stuck || ' messages waiting over 10 minutes. Is the delivery worker reachable?' end),
    jsonb_build_object('check', 'worker_calls', 'ok', v_net_total = 0 or v_net_fail * 2 < v_net_total,
      'details', format('%s of %s calls to the delivery worker failed in the last hour.', v_net_fail, v_net_total))
  );
  return v_checks;
end;
$$;
revoke all on function public.automation_health() from public, anon;
grant execute on function public.automation_health() to authenticated, service_role;

-- Only super admins (or the server) may read the details.
create or replace function public.automation_health_for_admin()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not private.is_platform_admin() and (select auth.role()) is distinct from 'service_role' then
    raise exception 'Not allowed' using errcode = '42501';
  end if;
  return public.automation_health();
end;
$$;
revoke all on function public.automation_health_for_admin() from public, anon;
grant execute on function public.automation_health_for_admin() to authenticated, service_role;
revoke execute on function public.automation_health() from authenticated;

-- Records state changes. Called from the 5-minute run and from the app's
-- health endpoint (which also covers the case where the scheduler stopped).
create or replace function public.record_automation_health()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_checks jsonb := public.automation_health();
  c        jsonb;
  v_last   public.automation_health_events%rowtype;
begin
  for c in select * from jsonb_array_elements(v_checks) loop
    select * into v_last from public.automation_health_events
      where check_name = c ->> 'check' order by detected_at desc limit 1;
    if not (c ->> 'ok')::boolean and (v_last.id is null or v_last.status = 'recovered') then
      insert into public.automation_health_events (check_name, status, details) values (c ->> 'check', 'failing', left(c ->> 'details', 2000));
    elsif (c ->> 'ok')::boolean and v_last.status = 'failing' then
      insert into public.automation_health_events (check_name, status, details) values (c ->> 'check', 'recovered', left(c ->> 'details', 2000));
    end if;
  end loop;
  return v_checks;
end;
$$;
revoke all on function public.record_automation_health() from public, anon, authenticated;
grant execute on function public.record_automation_health() to service_role;

create or replace function private.sweep_health()
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare v_bad integer;
begin
  select count(*) into v_bad from jsonb_array_elements(public.record_automation_health()) c where not (c ->> 'ok')::boolean;
  return v_bad;
end;
$$;
revoke all on function private.sweep_health() from public;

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
  foreach v_job in array array['sensors', 'doors', 'maintenance', 'escalations', 'auto_incidents', 'daily_summaries', 'weekly_summaries', 'health'] loop
    begin
      v_n := case v_job
        when 'sensors' then public.sweep_sensors()
        when 'doors' then private.sweep_doors()
        when 'maintenance' then public.sweep_maintenance()
        when 'escalations' then private.sweep_escalations()
        when 'auto_incidents' then private.sweep_auto_incidents()
        when 'daily_summaries' then private.sweep_daily_summaries()
        when 'weekly_summaries' then private.sweep_weekly_summaries()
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
