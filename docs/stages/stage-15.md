# Stage 15 — Compliance and operations (Priority 3)

Run `supabase/bundles/stage-15.sql` once in the Supabase SQL editor, after stage 14.

## Incidents
- **Type of incident** (temperature/humidity excursion, power failure, equipment failure, door left
  open, sensor fault, water leak, handling error, pest or hygiene, other) and **root cause type**
  (equipment, power supply, people, process, environment, supplier, sensor or data, unknown).
  Both appear on the incident page and in the Incident report.
- **Assignment**: choose who owns an incident on its page; they get an in-app notice and an e-mail.
  Viewers cannot be assigned. Incidents list has an "Assigned to me" view.
- **Warehouse incident owner** (warehouse page, owners/admins): new incidents in that warehouse,
  including automatic ones, are assigned to this person.
- **Escalation**: a warning or critical incident still open with no update (status change, comment
  or edit) for N hours (Company → Alerts and automation, default 24, 0 = off) is sent once to owners
  and admins (following warehouse routing). A new update resets it.

## Maintenance performance
- Maintenance page: last 90 days per equipment — tasks due, done (%), on time (%), still open,
  average delay. Cancelled and not-yet-due tasks are left out.
- Reports → **Maintenance performance** (CSV/PDF) for any period.

## Monthly compliance report
- On the 1st at 08:00 (first warehouse's time zone), owners, admins and managers receive last
  month per warehouse: share of device readings within limits, temperature excursions and average
  time to acknowledge, incidents opened/resolved/open, maintenance done and on time, calibration
  overdue and sensors offline. Simulated readings are excluded.
- Company switch and a personal switch (Your account). Full PDF/CSV stays under Reports.
- Notification text limit raised from 2,000 to 6,000 characters for this report.

## SMS and WhatsApp in India (already built, needs registration — not code)
Phone alerts use Twilio and are off until configured. For **SMS to Indian numbers**, TRAI requires
DLT registration before any message is delivered:
1. Register LexConv as a Principal Entity on one operator portal (Jio TrueConnect or Airtel DLT).
   Fee is about ₹5,900 including GST, usually valid one year; needs PAN, Udyam/GST and signatory ID.
2. Register a 6-character header (sender ID), for example `CCHAIN`.
3. Register the alert templates as **Service Implicit**, with variables for the alert text, e.g.
   `ColdChain OS: {#var#} {#var#}. Open {#var#}`.
4. Add the PE ID, header and template IDs to the Twilio sender settings (Twilio → India
   regulatory). Without this, Indian carriers drop the SMS.
**WhatsApp** via Twilio needs Meta Business verification and an approved message template for
business-initiated messages; Twilio and Meta charge per message. Neither has been tested yet.
