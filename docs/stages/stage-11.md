# Stage 11 — More automation (no equipment control)

Already present before this stage and left as is: limit alerts with warning/critical and alert
delay (0022), acknowledgement and resolution history (`alert_events`), maintenance schedules and
overdue alerts, daily summary, manual incident creation and incident reports.

## Added
- **Escalation level 2** (`companies.escalation_level2_minutes`, default 60, 0 = off): an alert
  still unacknowledged goes to the whole team except viewers, after level 1 (owners and admins).
  `alerts.escalation_level` records 0 / 1 / 2. Early warnings and maintenance never escalate.
- **Automatic incidents** (`companies.auto_incident_minutes`, default 30, 0 = off): a critical
  alert unresolved past the window opens one incident (`incidents.created_automatically`) whose
  description is built only from recorded data: the alert, readings received since (with
  simulated and manual readings counted separately), acknowledgement. Managers are notified.
- **Early warnings from trends** (`companies.trend_warnings`): from the last 60 minutes of actual
  readings in a zone (at least 4 readings over at least 20 minutes and a change of at least
  0.5 °C / 2 %RH), if the linear trend crosses a limit within 60 minutes a `trend_warning` alert
  is raised. It resolves itself when the trend reverses or the real limit alert takes over.
- **Maintenance reminders** (`companies.maintenance_reminder_days`, default 2): a `maintenance_due`
  info alert before the due date. Maintenance alerts resolve themselves when the task is completed
  or cancelled.
- **Weekly summary** (Mondays 08:00 local, `companies.weekly_summary`, `profiles.weekly_summary`):
  per zone min / max / average and share of readings outside the limits, alerts by type,
  incidents, maintenance. Daily and weekly summaries now state how many readings were simulated.
- **Automation log** (`automation_runs`, super admin only, `/admin/automation`): every 5-minute
  run and nightly clean-up with start, finish, status, per-job results and errors. A failing job
  is logged and no longer stops the others. Kept 30 days.

## Setup
Run `supabase/bundles/stage-11.sql`. Settings are under Company → Alerts and automation.
