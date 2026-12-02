"use server";

import { createHash, randomBytes } from "node:crypto";
import { revalidatePath } from "next/cache";
import { after } from "next/server";
import { processDeliveries } from "@/lib/delivery";
import { z } from "zod";
import { getAppContext } from "@/lib/auth/context";
import { fieldErrors, formValues, type FormState } from "@/lib/validation";

const NO_PERMISSION = "Only the owner, an admin, or a manager of this warehouse can manage sensors.";

const sensorSchema = z.object({
  name: z.string().trim().min(1, "Enter a name").max(120),
  externalDeviceId: z
    .string()
    .trim()
    .regex(/^[A-Za-z0-9._:-]{1,128}$/, "Use the serial number or device ID printed on the logger (letters, digits, . _ : -)"),
  type: z.enum(["temperature", "humidity", "temperature_humidity"]),
  zoneId: z.union([z.uuid(), z.literal("")]).transform((v) => (v === "" ? null : v)),
  manufacturer: z
    .string()
    .trim()
    .max(120)
    .transform((v) => (v === "" ? null : v)),
});

export async function registerSensor(_prev: FormState, formData: FormData): Promise<FormState> {
  const ctx = await getAppContext();
  const warehouseId = String(formData.get("warehouseId"));
  const values = formValues(formData, ["name", "externalDeviceId", "type", "zoneId", "manufacturer"]);
  const parsed = sensorSchema.safeParse(values);
  if (!parsed.success) return { fieldErrors: fieldErrors(parsed.error), values };

  const { data, error } = await ctx.supabase
    .from("sensors")
    .insert({
      company_id: ctx.company.companyId,
      warehouse_id: warehouseId,
      zone_id: parsed.data.zoneId,
      name: parsed.data.name,
      external_device_id: parsed.data.externalDeviceId,
      type: parsed.data.type,
      manufacturer: parsed.data.manufacturer,
    })
    .select("id")
    .single();
  if (error?.code === "53400") return { error: error.message, values };
  if (error || !data) {
    return {
      error: error?.code === "23505" ? "A sensor with this device ID is already registered." : NO_PERMISSION,
      values,
    };
  }
  revalidatePath(`/app/warehouses/${warehouseId}`);
  return { ok: true, message: `${parsed.data.name} registered. Open it to create its device key.`, data: { id: data.id } };
}

export async function updateSensorZone(_prev: FormState, formData: FormData): Promise<FormState> {
  const ctx = await getAppContext();
  const id = String(formData.get("id"));
  const zone = String(formData.get("zoneId") ?? "");
  const { data, error } = await ctx.supabase
    .from("sensors")
    .update({ zone_id: zone === "" ? null : zone })
    .eq("id", id)
    .select("id");
  if (error || !data?.length) return { error: NO_PERMISSION };
  revalidatePath(`/app/sensors/${id}`);
  return { ok: true, message: "Placement saved." };
}

export async function retireSensor(_prev: FormState, formData: FormData): Promise<FormState> {
  const ctx = await getAppContext();
  const id = String(formData.get("id"));
  const { data, error } = await ctx.supabase
    .from("sensors")
    .update({ status: "retired", archived_at: new Date().toISOString() })
    .eq("id", id)
    .select("id");
  if (error || !data?.length) return { error: NO_PERMISSION };
  await ctx.supabase.from("sensor_api_keys").update({ revoked_at: new Date().toISOString() }).eq("sensor_id", id).is("revoked_at", null);
  revalidatePath(`/app/sensors/${id}`);
  return { ok: true, message: "Sensor retired. Its keys no longer work." };
}

export async function createDeviceKey(_prev: FormState, formData: FormData): Promise<FormState> {
  const ctx = await getAppContext();
  const sensorId = String(formData.get("sensorId"));
  const name = String(formData.get("name") ?? "").trim().slice(0, 80) || null;

  const raw = `cco_live_${randomBytes(32).toString("base64url").replace(/[-_]/g, "").slice(0, 40).padEnd(40, "0")}`;
  const { error } = await ctx.supabase.from("sensor_api_keys").insert({
    company_id: ctx.company.companyId,
    sensor_id: sensorId,
    name,
    key_prefix: raw.slice(0, 16).replace(/[^A-Za-z0-9_]/g, ""),
    key_hash: createHash("sha256").update(raw, "utf8").digest("hex"),
  });
  if (error) return { error: NO_PERMISSION };
  revalidatePath(`/app/sensors/${sensorId}`);
  return { ok: true, message: "Copy this key now. It will not be shown again.", data: { key: raw } };
}

export async function revokeDeviceKey(_prev: FormState, formData: FormData): Promise<FormState> {
  const ctx = await getAppContext();
  const sensorId = String(formData.get("sensorId"));
  const { data, error } = await ctx.supabase
    .from("sensor_api_keys")
    .update({ revoked_at: new Date().toISOString() })
    .eq("id", String(formData.get("id")))
    .select("id");
  if (error || !data?.length) return { error: NO_PERMISSION };
  revalidatePath(`/app/sensors/${sensorId}`);
  return { ok: true };
}

export async function simulateReadings(_prev: FormState, formData: FormData): Promise<FormState> {
  const ctx = await getAppContext();
  const sensorId = String(formData.get("sensorId"));
  const excursion = formData.get("mode") === "excursion";
  const { data, error } = await ctx.supabase.rpc("simulate_readings", {
    p_sensor_id: sensorId,
    p_hours: excursion ? 1 : 24,
    p_excursion: excursion,
  });
  if (error) return { error: error.message };
  const result = (data ?? {}) as { accepted?: number; alerts?: number };
  if (result.alerts) after(() => processDeliveries(20).catch((e) => console.error("inline delivery failed", e)));
  revalidatePath("/app", "layout");
  return {
    ok: true,
    message: excursion
      ? `Simulated excursion sent: ${result.alerts ? "an alert was raised" : "no new alert (one is already open)"}.`
      : `${result.accepted ?? 0} simulated readings added for the last 24 hours.`,
  };
}

const calibrationSchema = z
  .object({
    sensorId: z.string().uuid(),
    calibratedOn: z.string().regex(/^\d{4}-\d{2}-\d{2}$/, "Choose the calibration date"),
    technician: z.string().trim().min(2, "Enter who calibrated it").max(120),
    reference: z.string().trim().max(200),
    tempOffset: z.coerce.number().min(-10, "Between -10 and 10 °C").max(10, "Between -10 and 10 °C"),
    humidityOffset: z.coerce.number().min(-20, "Between -20 and 20 %RH").max(20, "Between -20 and 20 %RH"),
    nextDue: z.string().regex(/^(\d{4}-\d{2}-\d{2})?$/),
    notes: z.string().trim().max(2000),
    certificatePath: z.string().max(400),
  })
  .refine((d) => !d.nextDue || d.nextDue > d.calibratedOn, { message: "The next due date must be after the calibration date", path: ["nextDue"] });

const CERT_SIGNATURES: Record<string, number[]> = {
  "application/pdf": [0x25, 0x50, 0x44, 0x46],
  "image/jpeg": [0xff, 0xd8, 0xff],
  "image/png": [0x89, 0x50, 0x4e, 0x47],
};

/** Records a calibration; the newest record sets the sensor's offsets and due date. */
export async function recordCalibration(input: Record<string, string>): Promise<{ ok: boolean; error?: string }> {
  const ctx = await getAppContext();
  const parsed = calibrationSchema.safeParse(input);
  if (!parsed.success) return { ok: false, error: parsed.error.issues[0]?.message ?? "Check the details." };
  const d = parsed.data;

  const { data: sensor } = await ctx.supabase.from("sensors").select("id, warehouse_id, company_id").eq("id", d.sensorId).maybeSingle();
  if (!sensor || sensor.company_id !== ctx.company.companyId) return { ok: false, error: "Sensor not found." };

  let certificatePath: string | null = null;
  if (d.certificatePath) {
    const prefix = `${sensor.company_id}/${sensor.id}/`;
    if (!d.certificatePath.startsWith(prefix) || d.certificatePath.includes("..")) return { ok: false, error: "Invalid file location." };
    const bucket = ctx.supabase.storage.from("calibration-certificates");
    const { data: blob } = await bucket.download(d.certificatePath);
    const head = blob ? new Uint8Array(await blob.slice(0, 8).arrayBuffer()) : new Uint8Array();
    const ok = blob && blob.size <= 10 * 1024 * 1024 && Object.values(CERT_SIGNATURES).some((sig) => sig.every((b, i) => head[i] === b));
    if (!ok) {
      await bucket.remove([d.certificatePath]);
      return { ok: false, error: "The certificate must be a PDF, JPEG or PNG up to 10 MB." };
    }
    certificatePath = d.certificatePath;
  }

  const { error } = await ctx.supabase.from("sensor_calibrations").insert({
    company_id: sensor.company_id,
    warehouse_id: sensor.warehouse_id,
    sensor_id: sensor.id,
    calibrated_on: d.calibratedOn,
    technician: d.technician,
    reference_instrument: d.reference || null,
    temp_offset_c: d.tempOffset,
    humidity_offset_pct: d.humidityOffset,
    next_due_on: d.nextDue || null,
    notes: d.notes || null,
    certificate_path: certificatePath,
  });
  if (error) {
    console.error("calibration insert failed", error.code, error.message);
    return { ok: false, error: error.code === "42501" ? "Only managers of this warehouse can record calibrations." : "Could not save the calibration." };
  }
  revalidatePath(`/app/sensors/${sensor.id}`);
  return { ok: true };
}
