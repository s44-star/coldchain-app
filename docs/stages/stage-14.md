# Stage 14 — Sensor readiness (Priority 2)

Run `supabase/bundles/stage-14.sql` once in the Supabase SQL editor, after stage 13.

## Calibration
- Sensor page → **Calibration**: date, technician, reference instrument, temperature and
  humidity correction, next due date, certificate (PDF/JPEG/PNG, private storage, 10 MB).
- Records cannot be edited or deleted (audit trail). The record with the latest calibration date
  sets the sensor's corrections and due date.
- New readings store the corrected value; the device's original value is kept in
  `raw_temperature_c` / `raw_humidity_pct`. Old readings are not changed.
- Reminders: info alert 14 days before the due date, warning once overdue; both close when a new
  calibration is recorded. Runs in the 5-minute job (`calibrations`).

## Device diagnostics
- Devices may send `battery_pct`, `rssi_dbm`, `firmware` with any reading. The sensor page shows
  them, the last contact, and how many readings were rejected (count and last time).
- **Installation** checklist on the sensor page: registered, key, zone, first reading, calibration.

## Doors
- Zone settings: "Alert if the door opens more than N times" within a window (0 = off, default).
- Sensor page: door openings for the last 7 days with how long each stayed open.
- Reports → **Door activity** (CSV/PDF) for any period.

## Hardware (untested)
- `hardware/esp32/coldchain_sensor` — reference firmware; never flashed yet. See `hardware/README.md`.
- `docs/hardware/INTEGRATIONS.md` — MQTT and Modbus gateway design. Not built.
