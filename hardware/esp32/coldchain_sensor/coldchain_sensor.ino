/*
 * ColdChain OS reference firmware for ESP32 — UNTESTED ON HARDWARE.
 *
 * Status: written against the documented API (POST /api/ingest/readings) but
 * not yet flashed to a real board. Treat it as a starting point and test it
 * on one unit, next to a calibrated thermometer, before installing anywhere.
 *
 * What it does
 *   - Reads a DS18B20 probe (temperature) every READ_INTERVAL_S.
 *   - Optionally reads a magnetic reed switch on a door (DOOR_PIN).
 *   - Sends readings with battery, Wi-Fi signal and firmware version.
 *   - Keeps up to 240 readings in memory while offline and sends them later
 *     with their original time (NTP), oldest first.
 *
 * What it never does
 *   - It does not switch any equipment. There are no relay outputs.
 *   - It does not invent readings: a failed probe read is skipped, not sent.
 *
 * Wiring
 *   DS18B20 data -> GPIO 4, with a 4.7 kΩ pull-up to 3.3 V
 *   Reed switch  -> GPIO 27 and GND (internal pull-up; closed = door shut)
 *
 * Libraries (Arduino Library Manager): OneWire, DallasTemperature, ArduinoJson 7.
 *
 * One device key per sensor: create the temperature sensor and the door
 * sensor separately in ColdChain OS and paste both keys below. Never commit
 * real keys to git.
 */

#include <WiFi.h>
#include <HTTPClient.h>
#include <WiFiClientSecure.h>
#include <OneWire.h>
#include <DallasTemperature.h>
#include <ArduinoJson.h>
#include <time.h>

// ---------- settings ----------
const char* WIFI_SSID      = "your-wifi";
const char* WIFI_PASSWORD  = "your-password";
const char* INGEST_URL     = "https://coldchain.lexconv.com/api/ingest/readings";
const char* TEMP_KEY       = "cco_live_REPLACE_ME";   // temperature sensor's device key
const char* DOOR_KEY       = "";                      // door sensor's key, or "" if no door switch
const char* FIRMWARE       = "cc-esp32 0.1.0-untested";
const int   ONE_WIRE_PIN   = 4;
const int   DOOR_PIN       = 27;
const int   BATTERY_PIN    = -1;     // ADC pin through a divider, or -1 if mains powered
const uint32_t READ_INTERVAL_S = 60;
// ------------------------------

struct Reading { time_t at; float temp; int8_t door; };  // door: -1 none, 0 shut, 1 open
const int BUF = 240;
Reading buf[BUF];
int head = 0, count = 0;

OneWire oneWire(ONE_WIRE_PIN);
DallasTemperature probes(&oneWire);

void push(const Reading& r) {
  buf[(head + count) % BUF] = r;
  if (count < BUF) count++; else head = (head + 1) % BUF;  // drop the oldest when full
}

bool timeIsSet() { return time(nullptr) > 1700000000; }

String iso(time_t t) {
  char out[25];
  strftime(out, sizeof out, "%Y-%m-%dT%H:%M:%SZ", gmtime(&t));
  return String(out);
}

int batteryPct() {
  if (BATTERY_PIN < 0) return -1;
  float v = analogReadMilliVolts(BATTERY_PIN) * 2 / 1000.0;  // assumes a 1:1 divider
  return constrain((int)((v - 3.3) / (4.2 - 3.3) * 100), 0, 100);
}

// Sends up to 50 buffered readings for one key. Returns true on HTTP 200.
bool sendBatch(const char* key, bool door, int n) {
  JsonDocument doc;
  JsonArray arr = doc["readings"].to<JsonArray>();
  int added = 0;
  for (int i = 0; i < n; i++) {
    const Reading& r = buf[(head + i) % BUF];
    if (door && r.door < 0) continue;
    JsonObject o = arr.add<JsonObject>();
    o["recorded_at"] = iso(r.at);
    if (door) o["door_open"] = r.door == 1; else o["temperature_c"] = r.temp;
    added++;
  }
  if (!added) return true;
  JsonObject last = arr[added - 1];
  last["rssi_dbm"] = WiFi.RSSI();
  last["firmware"] = FIRMWARE;
  int b = batteryPct();
  if (b >= 0) last["battery_pct"] = b;

  String body;
  serializeJson(doc, body);
  WiFiClientSecure tls;
  tls.setInsecure();  // TODO before production: pin the server's root CA with tls.setCACert(...)
  HTTPClient http;
  http.begin(tls, INGEST_URL);
  http.addHeader("Content-Type", "application/json");
  http.addHeader("Authorization", String("Bearer ") + key);
  int code = http.POST(body);
  http.end();
  Serial.printf("POST %s -> %d\n", door ? "door" : "temp", code);
  return code == 200;
}

void flush() {
  if (WiFi.status() != WL_CONNECTED || !count) return;
  while (count) {
    int n = min(count, 50);
    bool ok = sendBatch(TEMP_KEY, false, n);
    if (ok && strlen(DOOR_KEY)) ok = sendBatch(DOOR_KEY, true, n);
    if (!ok) return;  // keep them; try again next cycle
    head = (head + n) % BUF;
    count -= n;
  }
}

void setup() {
  Serial.begin(115200);
  pinMode(DOOR_PIN, INPUT_PULLUP);
  probes.begin();
  WiFi.mode(WIFI_STA);
  WiFi.begin(WIFI_SSID, WIFI_PASSWORD);
  configTime(0, 0, "pool.ntp.org", "time.google.com");
}

void loop() {
  static uint32_t last = 0;
  if (WiFi.status() != WL_CONNECTED) WiFi.reconnect();

  if (millis() - last >= READ_INTERVAL_S * 1000UL || last == 0) {
    last = millis();
    if (!timeIsSet()) {
      Serial.println("Waiting for network time; reading skipped.");
    } else {
      probes.requestTemperatures();
      float t = probes.getTempCByIndex(0);
      if (t == DEVICE_DISCONNECTED_C || t < -60 || t > 60) {
        Serial.println("Probe read failed; nothing sent for this interval.");
      } else {
        int8_t door = strlen(DOOR_KEY) ? (digitalRead(DOOR_PIN) == HIGH ? 1 : 0) : -1;
        push({ time(nullptr), t, door });
      }
    }
    flush();
  }
  delay(200);
}
