# Stage 10 — Alert automation

## What ships
- **Alert delay per zone** (`storage_zones.alert_delay_minutes`, 0–120): an alert is raised only
  after readings have stayed outside the limits for that long. Door openings and defrost
  spikes no longer page people. 0 keeps the old behaviour (alert at once). Once an alert is
  open, further readings update it immediately.
- **Escalation** (`companies.escalation_minutes`, default 15, 0 = off): an alert still *open*
  (not acknowledged) after the window is sent again to owners and admins, by e-mail and phone,
  once. Maintenance reminders never escalate. Runs in the 5-minute sweep.
- **Phone alerts** (SMS or WhatsApp, Twilio): critical alerts and escalations go to each
  person's mobile number (E.164, e.g. +919876543210) on the channel they choose under Your
  account. Company switch: `companies.phone_alerts`. Without Twilio variables, deliveries are
  marked `provider_not_configured` and nothing is sent or billed.
- **Daily summary** at 08:00 in the first warehouse's time zone: yesterday's min / max /
  average per zone, alerts raised, open alerts and sensors offline, e-mailed to owners, admins
  and managers (`companies.daily_summary`, `profiles.daily_summary`). Never sent to phones.
- **Not built on purpose:** switching equipment on or off. That needs hardware trials first.

## Setup
1. Run `supabase/bundles/stage-10.sql`.
2. Twilio (when ready): Vercel env `TWILIO_ACCOUNT_SID`, `TWILIO_AUTH_TOKEN` (sensitive), and
   `TWILIO_SMS_FROM` and/or `TWILIO_WHATSAPP_FROM`; for WhatsApp in production also
   `TWILIO_WHATSAPP_CONTENT_SID` (approved template with {{1}} = alert, {{2}} = link). Redeploy.
   India SMS needs DLT registration of the sender and template with the operator.
