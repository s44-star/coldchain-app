# Stage 12 — Door, power and water-leak sensors

## What ships
- `sensor_readings.door_open`, `power_ok`, `water_leak` (booleans) next to temperature and
  humidity. A reading needs at least one value. Sensor types `door`, `power`, `water_leak`, `multi`.
- **Door** (`storage_zones.door_alert_minutes`, default 10): alert once a door has been open longer
  than the zone allows; critical at three times the limit. Closing the door resolves it. A 5-minute
  sweep (`sweep_doors`) covers devices that only report when the state changes.
- **Power** (`power_ok = false`): critical at once; resolves when the device reports power back.
- **Water** (`water_leak = true`): critical at once; never resolves itself, a person must check.
- Critical power, water and door alerts escalate and open automatic incidents like the others.
- Device API: `{ "door_open": true }`, `{ "power_ok": false }`, `{ "water_leak": true }` alone or
  together with temperature; devices should send their state every interval as a heartbeat.
- The temperature log report leaves out state-only readings; states appear through alerts.
- Nothing here switches equipment.

## Setup
Run `supabase/bundles/stage-12.sql`.
