// Stage 11 live test: trend warning, limit alert, escalation 1 and 2, automatic incident.
import { chromium, devices } from "@playwright/test";

const BASE = process.env.BASE_URL;
const email = `delivered+cc11-${Date.now()}@resend.dev`;
const problems = [];
const log = (...a) => console.log("LIVE", ...a);
const browser = await chromium.launch();
const ctx = await browser.newContext({ ...devices["Pixel 7"] });
const page = await ctx.newPage();
page.on("pageerror", (e) => problems.push(`pageerror ${page.url()}: ${e.message.slice(0, 200)}`));
page.on("response", (r) => { if (r.status() >= 500) problems.push(`HTTP ${r.status()} ${r.url().slice(0, 120)}`); });
async function step(name, fn) {
  const t0 = Date.now();
  try { await fn(); log("ok  ", name, `(${Math.round((Date.now() - t0) / 1000)}s)`); }
  catch (e) { problems.push(`STEP FAILED ${name}: ${e.message.slice(0, 500).replace(/\n/g, " | ")}`); log("FAIL", name, page.url().replace(BASE, "")); }
}
const settle = () => page.waitForLoadState("networkidle").catch(() => {});
const mainText = async () => (await page.locator("main").innerText()).replace(/\s+/g, " ");
let key = "";
const post = (data) => page.request.post(`${BASE}/api/ingest/readings`, { headers: { Authorization: `Bearer ${key}`, "Content-Type": "application/json" }, data });

await step("signup + company", async () => {
  await page.goto(`${BASE}/signup`);
  await page.getByLabel("Full name").fill("CI Smoke Test");
  await page.getByLabel("Work e-mail").fill(email);
  await page.getByLabel("Password").fill("ci-smoke-password-123");
  await page.getByRole("button", { name: "Create account" }).click();
  await page.waitForURL(/onboarding/, { timeout: 20000 });
  await page.getByLabel("Company name").fill("CI smoke test company (delete me)");
  await page.getByLabel("Country").selectOption("IN");
  await page.getByRole("button", { name: "Create company" }).click();
  await page.waitForURL(/\/app$/, { timeout: 20000 });
});
await step("automation settings", async () => {
  await page.goto(`${BASE}/app/settings/company`); await settle();
  await page.getByLabel("Escalation 1: alert owners and admins again after").fill("20");
  await page.getByLabel("Escalation 2: alert the whole team after").fill("15");
  await page.getByRole("button", { name: "Save alert settings" }).click();
  await page.getByText("The second escalation must come after the first").waitFor({ timeout: 15000 });
  log("validation", "level 2 before level 1 refused");
  await page.getByLabel("Escalation 1: alert owners and admins again after").fill("5");
  await page.getByLabel("Escalation 2: alert the whole team after").fill("10");
  await page.getByLabel("Open an incident automatically for a critical alert unresolved after").fill("5");
  await page.getByRole("button", { name: "Save alert settings" }).click();
  await page.getByText("Alert settings saved.").waitFor({ timeout: 15000 });
  await page.reload(); await settle();
  log("saved values",
    await page.getByLabel("Escalation 1: alert owners and admins again after").inputValue(),
    await page.getByLabel("Escalation 2: alert the whole team after").inputValue(),
    await page.getByLabel("Open an incident automatically for a critical alert unresolved after").inputValue(),
    await page.getByLabel("Remind about maintenance before the due date").inputValue(),
    await page.getByLabel("Early warnings from trends").isChecked(),
    await page.getByLabel("Weekly summary e-mail, Mondays at 08:00").isChecked());
});
await step("account weekly option", async () => {
  await page.goto(`${BASE}/app/settings/account`); await settle();
  log("weekly summary checked", await page.getByLabel(/Weekly summary e-mail/).isChecked());
});
await step("warehouse, zone, sensor, key", async () => {
  await page.goto(`${BASE}/app/warehouses`); await settle();
  await page.getByLabel("Name", { exact: true }).fill("Smoke Hub");
  await page.getByRole("button", { name: "Add warehouse" }).click();
  await page.waitForURL(/\/app\/warehouses\/[0-9a-f-]{36}$/, { timeout: 20000 });
  await page.getByLabel("Zone name").fill("Chiller A");
  await page.getByRole("button", { name: "Add zone" }).click();
  await page.getByText("Chiller A added.").waitFor({ timeout: 15000 });
  await page.reload(); await settle();
  await page.getByLabel("Sensor name").fill("Probe 1");
  await page.getByLabel("Device ID or serial number").fill(`smoke-${Date.now()}`);
  await page.getByRole("button", { name: "Register sensor" }).click();
  await page.getByRole("link", { name: "Open sensor" }).click();
  await page.waitForURL(/\/app\/sensors\//, { timeout: 15000 });
  await page.getByRole("button", { name: "Create device key" }).click();
  await page.getByLabel("Device key").waitFor({ timeout: 15000 });
  key = await page.getByLabel("Device key").inputValue();
});
await step("trend: steady climb -> early warning", async () => {
  const now = Date.now();
  const r = await post({ readings: [[50, 4.0], [40, 4.8], [30, 5.6], [20, 6.4]].map(([m, t]) => ({ recorded_at: new Date(now - m * 60000).toISOString(), temperature_c: t })) });
  log("climb", r.status(), JSON.stringify(await r.json()));
  await page.goto(`${BASE}/app/alerts`); await settle();
  const text = await mainText();
  const m = text.match(/Chiller A heading above 8 °C.{0,200}/);
  if (!m) throw new Error("no early warning on the alerts page: " + text.slice(0, 300));
  log("warning", m[0]);
});
await step("limit crossed -> critical alert, warning closes", async () => {
  const r = await post({ recorded_at: new Date().toISOString(), temperature_c: 12.4 });
  log("spike", r.status(), JSON.stringify(await r.json()));
  await page.goto(`${BASE}/app/alerts`); await settle();
  const open = await mainText();
  log("open alerts", open.slice(0, 300));
  log("warning still open?", /heading above 8 °C/.test(open));
});
const t0 = Date.now();
const found = { l1: null, l2: null, inc: null };
await step("escalations and automatic incident (up to 17 min)", async () => {
  while (Date.now() - t0 < 17 * 60000 && !(found.l1 && found.l2 && found.inc)) {
    await page.goto(`${BASE}/app/notifications`); await settle();
    const n = await mainText();
    const mins = Math.round((Date.now() - t0) / 60000);
    if (!found.l1 && /Not acknowledged: Chiller A above 8/.test(n)) { found.l1 = mins; log("level 1 after", mins, "min"); }
    if (!found.l2 && /Still not acknowledged: Chiller A above 8/.test(n)) { found.l2 = mins; log("level 2 after", mins, "min"); }
    if (!found.inc && /Incident opened automatically/.test(n)) {
      found.inc = mins; log("incident notice after", mins, "min");
      await page.goto(`${BASE}/app/incidents`); await settle();
      await page.getByRole("link", { name: /Automatic: Chiller A above 8/ }).first().click(); await settle();
      log("incident page", (await mainText()).slice(0, 800));
    }
    if (!(found.l1 && found.l2 && found.inc)) await page.waitForTimeout(60000);
  }
  if (!(found.l1 && found.l2 && found.inc)) throw new Error(`missing: ${JSON.stringify(found)}`);
});
await step("alert page shows escalation", async () => {
  await page.goto(`${BASE}/app/alerts`); await settle();
  await page.getByRole("link", { name: /Chiller A above 8/ }).first().click(); await settle();
  log("alert url", page.url().replace(BASE, ""));
  log("alert header", (await mainText()).slice(0, 400));
});
await browser.close();
log("PROBLEMS", problems.length);
for (const p of problems) log("PROBLEM", p);
