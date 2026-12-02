# Stage 13 — Reliability, warehouse routing, two-step sign-in (Priority 1)

## Automation health
- `public.automation_health()` checks: scheduler ran in the last 15 min, last three 5-minute runs
  not all failed, runs not all slower than 60 s, nightly clean-up within 26 h, no delivery waiting
  over 10 min, at most half of the pg_net calls to the delivery worker failing in the last hour.
- State changes are stored in `automation_health_events` (super admins only) by the 5-minute run
  (`health` job) and by `GET /api/health/automation`.
- `GET /api/health/automation` → 200 healthy / 503 with the names of failing checks. Each call
  e-mails super admins once per change (Resend). It also detects a **stopped scheduler**, which
  the scheduler itself cannot report.
- Vercel cron calls it daily (Hobby plan limit). For 5-minute coverage add a free external monitor:
  **UptimeRobot** → New monitor → HTTP(s) → URL `https://coldchain.lexconv.com/api/health/automation`
  → interval 5 min → alert contact ceo@lexconv.com. (Free plan; no cost.)
- `/admin/automation` shows each check, its details and the history.

## Warehouse-wise alert routing (opt-in)
- Company → Alerts and automation → "Send alerts only to each warehouse's team".
- Off (default): unchanged, every non-viewer gets every alert.
- On: owners and admins get everything; managers get their assigned warehouses; operators and
  managers can be added to a warehouse's **alert team** (warehouse page). Escalation level 1
  (owners/admins), level 2 and automatic-incident notices follow the same rule.
- Per-warehouse escalation times override the company times (empty = company setting).

## Two-step sign-in (TOTP)
- Your account → "Set up two-step sign-in": QR code for Google/Microsoft Authenticator or Authy.
- After the password, users with an app enter a 6-digit code (`/login/verify`); the proxy blocks
  /app and /admin until they do.
- **Super admin panel requires it** (set `ADMIN_MFA_REQUIRED=false` in Vercel only in an emergency).
- Company option: require it for owners and admins.
- "Sign out all other devices" on Your account. Super admins can reset a user's two-step sign-in
  from /admin/users after confirming who is asking.
- Supabase: Authentication → Multi-Factor → TOTP must be enabled (it is on by default).

## Setup
Run `supabase/bundles/stage-13.sql`. Then set up UptimeRobot as above and two-step sign-in for your
own account before opening /admin.
