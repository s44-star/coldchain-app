"use server";

import { revalidatePath } from "next/cache";
import { redirect } from "next/navigation";
import { z } from "zod";
import { getAppContext } from "@/lib/auth/context";
import { countryCodeSchema, fieldErrors, formValues, type FormState } from "@/lib/validation";

const optional = (max: number) =>
  z
    .string()
    .trim()
    .max(max, `Use at most ${max} characters`)
    .transform((v) => (v === "" ? null : v));

const timezone = z
  .string()
  .trim()
  .refine((tz) => {
    try {
      new Intl.DateTimeFormat("en", { timeZone: tz });
      return true;
    } catch {
      return false;
    }
  }, "Choose a valid time zone");

const warehouseSchema = z.object({
  name: z.string().trim().min(2, "Enter a name").max(120),
  code: z
    .string()
    .trim()
    .toUpperCase()
    .regex(/^([A-Z0-9][A-Z0-9_-]{0,15})?$/, "Use up to 16 letters, digits, - or _")
    .transform((v) => (v === "" ? null : v)),
  type: z.enum(["cold_storage", "distribution_center", "pharmaceutical", "food_processing", "port_terminal", "other"]),
  countryCode: countryCodeSchema,
  city: optional(120),
  addressLine1: optional(200),
  timezone,
  contactName: optional(120),
  contactPhone: optional(32),
});

const FIELDS = ["name", "code", "type", "countryCode", "city", "addressLine1", "timezone", "contactName", "contactPhone"];

function toRow(d: z.infer<typeof warehouseSchema>) {
  return {
    name: d.name,
    code: d.code,
    type: d.type,
    country_code: d.countryCode,
    city: d.city,
    address_line1: d.addressLine1,
    timezone: d.timezone,
    contact_name: d.contactName,
    contact_phone: d.contactPhone,
  };
}

function friendly(code: string | undefined, fallback: string, message?: string): string {
  if (code === "53400" && message) return message;
  if (code === "23505") return "A warehouse with this name or code already exists.";
  if (code === "42501") return "You do not have permission to do this.";
  return fallback;
}

export async function createWarehouse(_prev: FormState, formData: FormData): Promise<FormState> {
  const ctx = await getAppContext();
  const values = formValues(formData, FIELDS);
  const parsed = warehouseSchema.safeParse(values);
  if (!parsed.success) return { fieldErrors: fieldErrors(parsed.error), values };

  const { data, error } = await ctx.supabase
    .from("warehouses")
    .insert({ ...toRow(parsed.data), company_id: ctx.company.companyId })
    .select("id")
    .single();
  if (error || !data) return { error: friendly(error?.code, "Could not add the warehouse.", error?.message), values };

  revalidatePath("/app", "layout");
  redirect(`/app/warehouses/${data.id}`);
}

export async function updateWarehouse(_prev: FormState, formData: FormData): Promise<FormState> {
  const ctx = await getAppContext();
  const id = String(formData.get("id"));
  const values = formValues(formData, FIELDS);
  const parsed = warehouseSchema.safeParse(values);
  if (!parsed.success) return { fieldErrors: fieldErrors(parsed.error), values };

  const { data, error } = await ctx.supabase.from("warehouses").update(toRow(parsed.data)).eq("id", id).select("id");
  if (error || !data?.length) return { error: friendly(error?.code, "Could not save. Only the owner or an admin can edit warehouses."), values };
  revalidatePath(`/app/warehouses/${id}`);
  return { ok: true, message: "Warehouse saved.", values };
}

export async function archiveWarehouse(_prev: FormState, formData: FormData): Promise<FormState> {
  const ctx = await getAppContext();
  const id = String(formData.get("id"));
  const { data, error } = await ctx.supabase
    .from("warehouses")
    .update({ archived_at: new Date().toISOString(), operational_status: "offline" })
    .eq("id", id)
    .select("id");
  if (error || !data?.length) return { error: "Only the owner or an admin can archive warehouses." };
  revalidatePath("/app", "layout");
  redirect("/app/warehouses");
}

export async function assignManager(_prev: FormState, formData: FormData): Promise<FormState> {
  const ctx = await getAppContext();
  const warehouseId = String(formData.get("warehouseId"));
  const { error } = await ctx.supabase.from("warehouse_assignments").insert({
    company_id: ctx.company.companyId,
    warehouse_id: warehouseId,
    user_id: String(formData.get("userId")),
  });
  if (error) return { error: error.code === "23505" ? "Already assigned." : "Could not assign this manager." };
  revalidatePath(`/app/warehouses/${warehouseId}`);
  return { ok: true };
}

export async function unassignManager(_prev: FormState, formData: FormData): Promise<FormState> {
  const ctx = await getAppContext();
  const warehouseId = String(formData.get("warehouseId"));
  const { data, error } = await ctx.supabase
    .from("warehouse_assignments")
    .delete()
    .eq("id", String(formData.get("id")))
    .select("id");
  if (error || !data?.length) return { error: "Could not remove this assignment." };
  revalidatePath(`/app/warehouses/${warehouseId}`);
  return { ok: true };
}

/** Alert team of a warehouse (used when the company routes alerts by warehouse). */
export async function addAlertRecipient(_prev: FormState, formData: FormData): Promise<FormState> {
  const ctx = await getAppContext();
  const warehouseId = String(formData.get("warehouseId"));
  const { error } = await ctx.supabase.from("warehouse_alert_recipients").insert({
    company_id: ctx.company.companyId,
    warehouse_id: warehouseId,
    user_id: String(formData.get("userId")),
  });
  if (error) {
    return {
      error: error.code === "23505" ? "Already on the alert team." : error.code === "23514" ? "Viewers cannot receive alerts." : "Only the owner or an admin can change alert teams.",
    };
  }
  revalidatePath(`/app/warehouses/${warehouseId}`);
  return { ok: true, message: "Added to the alert team." };
}

export async function removeAlertRecipient(_prev: FormState, formData: FormData): Promise<FormState> {
  const ctx = await getAppContext();
  const warehouseId = String(formData.get("warehouseId"));
  const { data, error } = await ctx.supabase.from("warehouse_alert_recipients").delete().eq("id", String(formData.get("id"))).select("id");
  if (error || !data?.length) return { error: "Only the owner or an admin can change alert teams." };
  revalidatePath(`/app/warehouses/${warehouseId}`);
  return { ok: true };
}

const escalationOverride = (label: string, min: number, max: number) =>
  z
    .string()
    .trim()
    .transform((v) => (v === "" ? null : Number(v)))
    .refine((v) => v === null || (Number.isInteger(v) && (v === 0 || (v >= min && v <= max))), `${label}: leave empty, 0 to switch off, or ${min} to ${max}`);

/** Escalation times for one warehouse; empty uses the company setting. */
export async function updateWarehouseEscalation(_prev: FormState, formData: FormData): Promise<FormState> {
  const ctx = await getAppContext();
  const warehouseId = String(formData.get("warehouseId"));
  const parsed = z
    .object({ one: escalationOverride("Escalation 1", 5, 240), two: escalationOverride("Escalation 2", 10, 720) })
    .refine((d) => d.one === null || d.two === null || d.two === 0 || d.two > d.one, { message: "Escalation 2 must come after escalation 1" })
    .safeParse({ one: String(formData.get("one") ?? ""), two: String(formData.get("two") ?? "") });
  if (!parsed.success) return { error: parsed.error.issues[0]?.message ?? "Check the values." };
  const { data, error } = await ctx.supabase
    .from("warehouses")
    .update({ escalation_minutes: parsed.data.one, escalation_level2_minutes: parsed.data.two })
    .eq("id", warehouseId)
    .select("id");
  if (error || !data?.length) return { error: "Only the owner or an admin can change escalation times." };
  revalidatePath(`/app/warehouses/${warehouseId}`);
  return { ok: true, message: "Escalation times saved." };
}

/** Default assignee for new incidents in a warehouse (owners and admins). */
export async function updateIncidentOwner(_prev: FormState, formData: FormData): Promise<FormState> {
  const ctx = await getAppContext();
  const warehouseId = String(formData.get("warehouseId"));
  const raw = String(formData.get("userId") ?? "");
  const userId = raw === "" ? null : z.uuid().safeParse(raw).success ? raw : undefined;
  if (userId === undefined) return { error: "Choose a person." };
  if (userId) {
    const { data: m } = await ctx.supabase.from("company_members").select("role").eq("company_id", ctx.company.companyId).eq("user_id", userId).maybeSingle();
    if (!m || m.role === "viewer") return { error: "Choose someone who can work on incidents (not a viewer)." };
  }
  const { data, error } = await ctx.supabase.from("warehouses").update({ incident_owner: userId }).eq("id", warehouseId).select("id");
  if (error || !data?.length) return { error: "Only the owner or an admin can choose the incident owner." };
  revalidatePath(`/app/warehouses/${warehouseId}`);
  return { ok: true, message: userId ? "Incident owner saved." : "New incidents will start unassigned." };
}
