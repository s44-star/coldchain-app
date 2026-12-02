"use server";

import { revalidatePath } from "next/cache";
import { getAppContext } from "@/lib/auth/context";
import { can } from "@/lib/auth/roles";
import { z } from "zod";
import { companyDetailsSchema, fieldErrors, formValues, type FormState } from "@/lib/validation";

const FIELDS = [
  "name",
  "countryCode",
  "vatNumber",
  "registrationNumber",
  "billingEmail",
  "addressLine1",
  "addressLine2",
  "city",
  "postalCode",
];

export async function updateCompany(_prev: FormState, formData: FormData): Promise<FormState> {
  const ctx = await getAppContext();
  if (!can.editCompany(ctx.role)) return { error: "Only the owner or an admin can edit company details." };

  const values = formValues(formData, FIELDS);
  const parsed = companyDetailsSchema.safeParse(values);
  if (!parsed.success) return { fieldErrors: fieldErrors(parsed.error), values };
  const d = parsed.data;

  const { error } = await ctx.supabase
    .from("companies")
    .update({
      name: d.name,
      country_code: d.countryCode,
      vat_number: d.vatNumber,
      registration_number: d.registrationNumber,
      billing_email: d.billingEmail,
      address_line1: d.addressLine1,
      address_line2: d.addressLine2,
      city: d.city,
      postal_code: d.postalCode,
    })
    .eq("id", ctx.company.companyId);

  if (error) {
    console.error("company update failed", error.code, error.message);
    return { error: "Could not save company details. Try again.", values };
  }
  revalidatePath("/app", "layout");
  return { ok: true, message: "Company details saved.", values };
}

const minutes = (label: string, min: number, max: number) =>
  z.coerce
    .number()
    .int(`${label}: whole minutes only`)
    .refine((v) => v === 0 || (v >= min && v <= max), `${label}: use 0 to switch off, or ${min} to ${max}`);

const automationSchema = z
  .object({
    escalationMinutes: minutes("First escalation", 5, 240),
    escalationLevel2Minutes: minutes("Second escalation", 10, 720),
    autoIncidentMinutes: minutes("Automatic incident", 5, 1440),
    reminderDays: z.coerce.number().int("Reminder: whole days only").min(0, "Reminder: 0 to 30 days").max(30, "Reminder: 0 to 30 days"),
    incidentHours: z.coerce.number().int("Incident escalation: whole hours only").min(0, "Incident escalation: 0 to 168 hours").max(168, "Incident escalation: 0 to 168 hours"),
  })
  .refine((d) => d.escalationLevel2Minutes === 0 || d.escalationLevel2Minutes > d.escalationMinutes, {
    message: "The second escalation must come after the first",
  });

/** Escalation window, phone alerts and the daily summary. */
export async function updateAutomation(_prev: FormState, formData: FormData): Promise<FormState> {
  const ctx = await getAppContext();
  if (!can.editCompany(ctx.role)) return { error: "Only the owner or an admin can change alert settings." };
  const parsed = automationSchema.safeParse(
    Object.fromEntries(
      ["escalationMinutes", "escalationLevel2Minutes", "autoIncidentMinutes", "reminderDays", "incidentHours"].map((k) => [k, String(formData.get(k) ?? "")]),
    ),
  );
  if (!parsed.success) return { error: parsed.error.issues[0]?.message ?? "Check the values." };

  const { error } = await ctx.supabase
    .from("companies")
    .update({
      escalation_minutes: parsed.data.escalationMinutes,
      escalation_level2_minutes: parsed.data.escalationLevel2Minutes,
      auto_incident_minutes: parsed.data.autoIncidentMinutes,
      maintenance_reminder_days: parsed.data.reminderDays,
      incident_escalation_hours: parsed.data.incidentHours,
      monthly_report: formData.get("monthlyReport") === "on",
      phone_alerts: formData.get("phoneAlerts") === "on",
      trend_warnings: formData.get("trendWarnings") === "on",
      route_alerts_by_warehouse: formData.get("routeAlertsByWarehouse") === "on",
      require_mfa_for_admins: formData.get("requireMfa") === "on",
      daily_summary: formData.get("dailySummary") === "on",
      weekly_summary: formData.get("weeklySummary") === "on",
    })
    .eq("id", ctx.company.companyId);
  if (error) {
    console.error("automation update failed", error.code, error.message);
    return { error: "Could not save alert settings. Try again." };
  }
  revalidatePath("/app/settings/company");
  return { ok: true, message: "Alert settings saved." };
}
