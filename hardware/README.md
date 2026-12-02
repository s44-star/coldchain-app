# Hardware

**Nothing in this folder has been tested on a real device yet.** It is reference
code written against the documented ingestion API. Before using it at a site:

1. Flash one board and leave it beside a calibrated reference thermometer for a day.
2. Compare readings in ColdChain OS with the reference; record the difference as a
   calibration on the sensor's page (it is then applied to every reading).
3. Unplug Wi-Fi for 30 minutes and confirm the buffered readings arrive afterwards
   with their original times.
4. Only then install.

| Path | What it is |
| --- | --- |
| `esp32/coldchain_sensor/` | ESP32 + DS18B20 probe + optional door reed switch. Sends readings, battery, signal, firmware; buffers while offline. No outputs: it never switches equipment. |

The API contract lives in `src/app/api/ingest/readings/route.ts`. Gateways for
MQTT and Modbus devices are described in `docs/hardware/INTEGRATIONS.md`.
