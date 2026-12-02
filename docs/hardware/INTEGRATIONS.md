# Connecting other devices (design, not yet built)

ColdChain OS accepts readings over HTTPS today: `POST /api/ingest/readings` with a
per-sensor device key. Anything that can make an HTTPS request can report directly.
Many industrial devices cannot, so they need a small gateway. **None of the gateways
below exists yet, and none has been tested with hardware.** This is the plan.

## Principle

The cloud never talks to field protocols. A gateway on site reads devices locally,
then posts to the same HTTPS endpoint with the same device keys. The database, alert
rules and reports stay unchanged. Gateways only read; they never write to a PLC or
switch equipment.

## MQTT (LoRaWAN servers, Zigbee2MQTT, Shelly, Tasmota, many Wi-Fi sensors)

- A bridge service (Node or Python, runs on a Raspberry Pi or a small VM) subscribes
  to topics, maps each topic to a ColdChain device key, converts the payload to
  `{ recorded_at, temperature_c, humidity_pct, door_open, ... }` and posts in batches.
- Mapping file example:
  ```yaml
  - topic: zigbee2mqtt/coldroom-1
    key_env: KEY_COLDROOM_1          # keys come from environment, never the file
    map: { temperature: temperature_c, humidity: humidity_pct, contact: "!door_open" }
  ```
- Offline: the bridge keeps a local SQLite queue and sends oldest first, up to 500
  readings per request (the API's limit).
- Cost: free software (Mosquitto, the bridge); hardware about ₹4,000–6,000 for a
  Raspberry Pi with case and power supply. A hosted MQTT broker is not needed.

## Modbus RTU / TCP (temperature controllers, energy meters, PLCs)

- A gateway polls registers on a schedule (for example every 60 s), applies scale
  and offset from a register map, and posts like the MQTT bridge.
- Register maps differ per controller model (Dixell, Carel, Eliwell and others). Each
  model must be mapped and checked against its manual and a real unit; we will not
  claim support for a model until that is done.
- RS-485 needs a USB adapter (about ₹500–1,500) or an industrial gateway.
- Read-only function codes (03, 04) only. Write codes are disabled in the gateway.

## Order of work when hardware is available

1. ESP32 reference firmware (`hardware/esp32`) on one unit, one week.
2. MQTT bridge with one Zigbee or Shelly sensor.
3. Modbus gateway with one controller model whose manual we have.
