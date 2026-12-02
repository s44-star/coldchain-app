import type { Metadata } from "next";
import Link from "next/link";
import { notFound } from "next/navigation";
import { PageHeader } from "@/components/app/page-header";
import { ActionForm } from "@/components/forms/action-form";
import { SubmitButton } from "@/components/forms/form-parts";
import { SensorStatusBadge } from "@/components/status";
import { Badge } from "@/components/ui/badge";
import { Callout } from "@/components/ui/callout";
import { Panel, PanelBody, PanelHeader } from "@/components/ui/panel";
import { TBody, THead, Table, Td, Th, Tr } from "@/components/ui/table";
import { getAppContext } from "@/lib/auth/context";
import { can } from "@/lib/auth/roles";
import { formatDateTime } from "@/lib/format";
import { SENSOR_TYPES } from "@/lib/labels";
import { timeAgo } from "@/lib/monitoring";
import { siteOrigin } from "@/lib/rate-limit";
import { DeviceKeyForm, SensorZoneForm, SimulateForm } from "../../monitoring-forms";
import { retireSensor, revokeDeviceKey } from "../actions";
import { CalibrationForm } from "./calibration-form";

export const metadata: Metadata = { title: "Sensor" };

export default async function SensorPage({ params }: { params: Promise<{ id: string }> }) {
  const { id } = await params;
  const ctx = await getAppContext();

  const { data: s } = await ctx.supabase.from("sensors").select("*").eq("id", id).maybeSingle();
  if (!s || s.company_id !== ctx.company.companyId) notFound();

  const [{ data: warehouse }, { data: zones }, { data: keys }, { data: assignments }, { data: lastState }] = await Promise.all([
    ctx.supabase.from("warehouses").select("id, name, timezone").eq("id", s.warehouse_id).single(),
    ctx.supabase.from("storage_zones").select("id, name").eq("warehouse_id", s.warehouse_id).is("archived_at", null).order("name"),
    ctx.supabase.from("sensor_api_keys").select("id, name, key_prefix, created_at, last_used_at, revoked_at").eq("sensor_id", id).order("created_at", { ascending: false }),
    ctx.supabase.from("warehouse_assignments").select("user_id").eq("warehouse_id", s.warehouse_id),
    ctx.supabase
      .from("sensor_readings")
      .select("recorded_at, door_open, power_ok, water_leak, source")
      .eq("sensor_id", id)
      .or("door_open.not.is.null,power_ok.not.is.null,water_leak.not.is.null")
      .order("recorded_at", { ascending: false })
      .limit(1)
      .maybeSingle(),
  ]);
  const [{ data: calibrations }, { data: doorEvents }] = await Promise.all([
    ctx.supabase
      .from("sensor_calibrations")
      .select("id, calibrated_on, technician, reference_instrument, temp_offset_c, humidity_offset_pct, next_due_on, certificate_path, notes")
      .eq("sensor_id", id)
      .order("calibrated_on", { ascending: false })
      .order("created_at", { ascending: false })
      .limit(20),
    ctx.supabase.rpc("door_events", { p_warehouse: s.warehouse_id, p_from: weekAgo(), p_to: inAMinute() }),
  ]);
  const certPaths = (calibrations ?? []).map((c) => c.certificate_path).filter((p): p is string => Boolean(p));
  const { data: signed } = certPaths.length
    ? await ctx.supabase.storage.from("calibration-certificates").createSignedUrls(certPaths, 600)
    : { data: [] as { path: string | null; signedUrl: string }[] };
  const certUrl = (path: string | null) => (path ? (signed?.find((x) => x.path === path)?.signedUrl ?? undefined) : undefined);
  const myDoorEvents = (doorEvents ?? []).filter((e) => e.sensor_id === id).slice(0, 50);
  const today = todayIso();
  const calStatus = !s.calibration_due_on
    ? { tone: "neutral" as const, text: calibrations?.length ? "No next date set" : "Not recorded" }
    : s.calibration_due_on < today
      ? { tone: "critical" as const, text: `Overdue since ${s.calibration_due_on}` }
      : { tone: "ok" as const, text: `Due ${s.calibration_due_on}` };
  const steps = [
    { label: "Registered", done: true },
    { label: "Device key created", done: (keys ?? []).length > 0 },
    { label: "Placed in a zone", done: Boolean(s.zone_id) },
    { label: "First reading received", done: Boolean(s.last_reading_at) },
    { label: "Calibration recorded", done: (calibrations ?? []).length > 0 },
  ];

  const states = lastState
    ? [
        lastState.door_open === null ? null : { label: "Door", value: lastState.door_open ? "Open" : "Closed", bad: lastState.door_open },
        lastState.power_ok === null ? null : { label: "Mains power", value: lastState.power_ok ? "On" : "Off", bad: !lastState.power_ok },
        lastState.water_leak === null ? null : { label: "Water", value: lastState.water_leak ? "Detected" : "Dry", bad: lastState.water_leak },
      ].filter((x): x is { label: string; value: string; bad: boolean } => x !== null)
    : [];

  const canManage = can.editCompany(ctx.role) || (ctx.role === "warehouse_manager" && (assignments ?? []).some((a) => a.user_id === ctx.userId));
  const zone = (zones ?? []).find((z) => z.id === s.zone_id);
  const endpoint = `${await siteOrigin()}/api/ingest/readings`;
  const retired = s.status === "retired";

  return (
    <>
      <PageHeader
        title={s.name}
        description={
          <>
            <Link href={`/app/warehouses/${s.warehouse_id}`} className="text-primary underline-offset-4 hover:underline">
              {warehouse?.name}
            </Link>
            {zone ? (
              <>
                {", "}
                <Link href={`/app/zones/${zone.id}`} className="text-primary underline-offset-4 hover:underline">
                  {zone.name}
                </Link>
              </>
            ) : ", not placed in a zone"}
          </>
        }
        actions={<SensorStatusBadge value={s.status} />}
      />

      <div className="grid gap-6">
        <Panel>
          <PanelBody className="grid gap-4 py-5 sm:grid-cols-3">
            <div>
              <p className="type-caption text-ink-muted">Device ID</p>
              <p className="type-small font-medium text-ink">{s.external_device_id}</p>
            </div>
            <div>
              <p className="type-caption text-ink-muted">Measures</p>
              <p className="type-small font-medium text-ink">{SENSOR_TYPES[s.type]}</p>
            </div>
            <div>
              <p className="type-caption text-ink-muted">Last reading</p>
              <p className="type-small font-medium text-ink">{timeAgo(s.last_reading_at)}</p>
            </div>
            {states.map((st) => (
              <div key={st.label}>
                <p className="type-caption text-ink-muted">{st.label}</p>
                <p className="type-small font-medium text-ink">
                  <Badge tone={st.bad ? "critical" : "ok"}>{st.value}</Badge>
                  <span className="ml-2 type-caption text-ink-muted">
                    {lastState?.source === "simulated" ? "simulated, " : ""}
                    {timeAgo(lastState?.recorded_at ?? null)}
                  </span>
                </p>
              </div>
            ))}
          </PanelBody>
        </Panel>

        <div className="grid gap-6 lg:grid-cols-2">
          <Panel>
            <PanelHeader title="Installation" description="Steps to bring this sensor online." />
            <PanelBody>
              <ol className="grid gap-2 type-small">
                {steps.map((st, i) => (
                  <li key={st.label} className="flex items-center gap-3">
                    <Badge tone={st.done ? "ok" : "neutral"}>{st.done ? "Done" : `Step ${i + 1}`}</Badge>
                    <span className={st.done ? "text-ink" : "text-ink-muted"}>{st.label}</span>
                  </li>
                ))}
              </ol>
            </PanelBody>
          </Panel>
          <Panel>
            <PanelHeader title="Device health" description="Reported by the device with its readings, when it supports it." />
            <PanelBody className="grid gap-3 sm:grid-cols-2 type-small">
              <p>
                <span className="block type-caption text-ink-muted">Last contact</span>
                {timeAgo(s.last_seen_at)}
              </p>
              <p>
                <span className="block type-caption text-ink-muted">Battery</span>
                {s.battery_pct === null ? "Not reported" : `${s.battery_pct}%`}
              </p>
              <p>
                <span className="block type-caption text-ink-muted">Signal</span>
                {s.signal_rssi === null ? "Not reported" : `${s.signal_rssi} dBm${s.signal_rssi < -80 ? " (weak)" : ""}`}
              </p>
              <p>
                <span className="block type-caption text-ink-muted">Firmware</span>
                {s.firmware_version ?? "Not reported"}
              </p>
              <p className="sm:col-span-2">
                <span className="block type-caption text-ink-muted">Rejected readings</span>
                {s.rejected_total === 0
                  ? "None"
                  : `${s.rejected_total} in total, last ${timeAgo(s.last_rejected_at)}. Usually a missing value or a clock far off; check the device time.`}
              </p>
            </PanelBody>
          </Panel>
        </div>

        <Panel>
          <PanelHeader
            title="Calibration"
            description={`Corrections applied to new readings: ${Number(s.temp_offset_c) >= 0 ? "+" : ""}${s.temp_offset_c} °C, ${Number(s.humidity_offset_pct) >= 0 ? "+" : ""}${s.humidity_offset_pct} %RH. The device's original value is kept with every corrected reading.`}
            actions={<Badge tone={calStatus.tone}>{calStatus.text}</Badge>}
          />
          <PanelBody className="grid gap-5">
            {(calibrations ?? []).length ? (
              <Table caption="Calibration history">
                <THead>
                  <tr>
                    <Th>Date</Th>
                    <Th>Technician</Th>
                    <Th>Correction</Th>
                    <Th>Next due</Th>
                    <Th>Certificate</Th>
                  </tr>
                </THead>
                <TBody>
                  {(calibrations ?? []).map((c) => (
                    <Tr key={c.id}>
                      <Td className="whitespace-nowrap">{c.calibrated_on}</Td>
                      <Td>
                        {c.technician}
                        {c.reference_instrument ? <span className="block type-caption text-ink-muted">{c.reference_instrument}</span> : null}
                      </Td>
                      <Td className="tabular whitespace-nowrap">
                        {c.temp_offset_c} °C / {c.humidity_offset_pct} %RH
                      </Td>
                      <Td className="whitespace-nowrap">{c.next_due_on ?? "—"}</Td>
                      <Td>
                        {certUrl(c.certificate_path) ? (
                          <a href={certUrl(c.certificate_path)} className="text-primary underline underline-offset-4" target="_blank" rel="noreferrer">
                            Open
                          </a>
                        ) : (
                          "—"
                        )}
                      </Td>
                    </Tr>
                  ))}
                </TBody>
              </Table>
            ) : (
              <p className="type-small text-ink-muted">No calibration recorded yet.</p>
            )}
            {canManage && !retired ? <CalibrationForm companyId={s.company_id} sensorId={id} today={today} /> : null}
          </PanelBody>
        </Panel>

        {myDoorEvents.length ? (
          <Panel>
            <PanelHeader title="Door openings, last 7 days" description={`Times in ${warehouse?.timezone ?? "UTC"}.`} />
            <PanelBody>
              <Table caption="Door openings">
                <THead>
                  <tr>
                    <Th>Opened</Th>
                    <Th>Closed</Th>
                    <Th className="text-right">Open for</Th>
                  </tr>
                </THead>
                <TBody>
                  {myDoorEvents.map((e) => (
                    <Tr key={e.opened_at}>
                      <Td className="whitespace-nowrap">
                        {formatDateTime(e.opened_at, warehouse?.timezone ?? "UTC")}
                        {e.simulated ? <span className="ml-2 type-caption text-ink-muted">simulated</span> : null}
                      </Td>
                      <Td className="whitespace-nowrap">{e.closed_at ? formatDateTime(e.closed_at, warehouse?.timezone ?? "UTC") : "Still open"}</Td>
                      <Td numeric>{`${e.open_minutes} min`}</Td>
                    </Tr>
                  ))}
                </TBody>
              </Table>
            </PanelBody>
          </Panel>
        ) : null}

        {canManage && !retired ? (
          <>
            <Panel>
              <PanelHeader title="Device keys" description="The logger sends this key with every reading. Create one per device; withdraw it if a device is lost." />
              <PanelBody className="grid gap-5">
                <DeviceKeyForm sensorId={id} />
                {keys?.length ? (
                  <Table caption="Device keys">
                    <THead>
                      <tr>
                        <Th>Key</Th>
                        <Th>Last used</Th>
                        <Th>Status</Th>
                        <Th className="text-right">
                          <span className="sr-only">Actions</span>
                        </Th>
                      </tr>
                    </THead>
                    <TBody>
                      {keys.map((k) => (
                        <Tr key={k.id}>
                          <Td>
                            <span className="font-mono text-xs">{k.key_prefix}…</span>
                            {k.name ? <span className="block type-caption text-ink-muted">{k.name}</span> : null}
                          </Td>
                          <Td className="tabular text-ink-muted">{timeAgo(k.last_used_at)}</Td>
                          <Td>{k.revoked_at ? <Badge>Withdrawn</Badge> : <Badge tone="ok">Active</Badge>}</Td>
                          <Td className="text-right">
                            {!k.revoked_at ? (
                              <ActionForm action={revokeDeviceKey} hidden={{ id: k.id, sensorId: id }} className="justify-end" confirm="Withdraw this key? The device stops reporting until it gets a new one.">
                                <SubmitButton size="sm" variant="ghost" pendingLabel="Withdrawing">
                                  Withdraw
                                </SubmitButton>
                              </ActionForm>
                            ) : null}
                          </Td>
                        </Tr>
                      ))}
                    </TBody>
                  </Table>
                ) : null}
              </PanelBody>
            </Panel>

            <Panel>
              <PanelHeader title="Connect the logger" description="Give this to whoever sets up the device." />
              <PanelBody className="grid gap-3 type-small text-ink-muted">
                <p>
                  Send an HTTPS <strong className="text-ink">POST</strong> to the address below with the device key in the{" "}
                  <code className="text-ink">Authorization</code> header. Readings appear within seconds.
                </p>
                <pre className="overflow-x-auto rounded-control bg-surface-2 p-4 font-mono text-xs leading-relaxed text-ink [contain:inline-size]">
{`POST ${endpoint}
Authorization: Bearer <device key>
Content-Type: application/json

{ "temperature_c": 4.2, "humidity_pct": 61 }

// or up to 500 buffered readings:
{ "readings": [
  { "recorded_at": "2026-11-25T14:35:00Z", "temperature_c": 4.2 }
] }

// on/off sensors, sent every interval as a heartbeat:
{ "door_open": false }     // true = open
{ "power_ok": true }       // false = no mains power
{ "water_leak": false }    // true = water detected`}
                </pre>
              </PanelBody>
            </Panel>

            <Panel>
              <PanelHeader title="Placement" />
              <PanelBody>
                <SensorZoneForm sensorId={id} zoneId={s.zone_id} zones={zones ?? []} />
              </PanelBody>
            </Panel>

            <Panel>
              <PanelHeader title="Simulated data" description="For demos and training without hardware." />
              <PanelBody className="grid gap-4">
                <Callout tone="warn" title="Simulated readings are labelled everywhere">
                  They show a Simulated data badge on dashboards and reports, and alerts they raise start with “Simulated”.
                </Callout>
                {s.zone_id ? <SimulateForm sensorId={id} /> : <p className="type-small text-ink-muted">Place the sensor in a zone first.</p>}
              </PanelBody>
            </Panel>

            <ActionForm action={retireSensor} hidden={{ id }} confirm={`Retire ${s.name}? Its keys stop working; its readings stay in reports.`}>
              <SubmitButton size="sm" variant="danger" pendingLabel="Retiring">
                Retire sensor
              </SubmitButton>
            </ActionForm>
          </>
        ) : retired ? (
          <Callout tone="info" title="This sensor is retired">Its readings remain in reports.</Callout>
        ) : null}
      </div>
    </>
  );
}

function weekAgo(): string {
  return new Date(Date.now() - 7 * 86_400_000).toISOString();
}

function inAMinute(): string {
  return new Date(Date.now() + 60_000).toISOString();
}

function todayIso(): string {
  return new Date().toISOString().slice(0, 10);
}
