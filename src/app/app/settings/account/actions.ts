"use server";

import { revalidatePath } from "next/cache";
import { z } from "zod";
import { getAppContext } from "@/lib/auth/context";
import { fieldErrors, formValues, fullNameSchema, passwordSchema, type FormState } from "@/lib/validation";

export async function updateProfile(_prev: FormState, formData: FormData): Promise<FormState> {
  const ctx = await getAppContext();
  const values = formValues(formData, ["fullName", "phone"]);
  const parsed = z
    .object({
      fullName: fullNameSchema,
      phone: z
        .string()
        .trim()
        .max(32, "Use at most 32 characters")
        .regex(/^[+0-9 ()-]*$/, "Use digits, spaces and + only")
        .transform((v) => v.replace(/[^0-9+]/g, ""))
        .refine((v) => v === "" || /^\+[1-9][0-9]{7,14}$/.test(v), "Start with + and the country code, for example +91 98765 43210")
        .transform((v) => (v === "" ? null : v)),
    })
    .safeParse(values);
  if (!parsed.success) return { fieldErrors: fieldErrors(parsed.error), values };

  const { error } = await ctx.supabase
    .from("profiles")
    .update({
      full_name: parsed.data.fullName,
      phone: parsed.data.phone,
      email_alerts: formData.get("emailAlerts") === "on",
      daily_summary: formData.get("dailySummary") === "on",
      weekly_summary: formData.get("weeklySummary") === "on",
      monthly_report: formData.get("monthlyReport") === "on",
      phone_alert_channel: (["off", "sms", "whatsapp"] as const).find((c) => c === formData.get("phoneChannel")) ?? "whatsapp",
    })
    .eq("id", ctx.userId);
  if (error) return { error: "Could not save your details. Try again.", values };
  revalidatePath("/app", "layout");
  return { ok: true, message: "Your details are saved.", values };
}

export async function changePassword(_prev: FormState, formData: FormData): Promise<FormState> {
  const ctx = await getAppContext();
  const parsed = passwordSchema.safeParse(formData.get("password"));
  if (!parsed.success) return { fieldErrors: { password: parsed.error.issues[0]?.message ?? "Invalid" } };
  if (formData.get("password") !== formData.get("confirm")) return { fieldErrors: { confirm: "The passwords do not match" } };

  const { error } = await ctx.supabase.auth.updateUser({ password: parsed.data });
  if (error) {
    if (error.code === "same_password") return { fieldErrors: { password: "Choose a password you have not used here" } };
    if (error.code === "reauthentication_needed") return { error: "For security, sign out and sign in again, then change your password." };
    return { error: "Could not change your password. Try again." };
  }
  return { ok: true, message: "Password changed." };
}

export type MfaSetup = { factorId: string; qr: string; secret: string } | null;

/** Starts authenticator-app setup. Unfinished earlier attempts are removed first. */
export async function startMfaSetup(): Promise<{ setup?: MfaSetup; error?: string }> {
  const ctx = await getAppContext();
  const { data: factors } = await ctx.supabase.auth.mfa.listFactors();
  for (const f of factors?.all ?? []) {
    if (f.status !== "verified") await ctx.supabase.auth.mfa.unenroll({ factorId: f.id });
  }
  if (factors?.totp?.some((f) => f.status === "verified")) return { error: "Two-step sign-in is already on." };

  const { data, error } = await ctx.supabase.auth.mfa.enroll({ factorType: "totp", friendlyName: `Authenticator ${Date.now()}` });
  if (error || !data) {
    console.error("mfa enroll failed", error?.message);
    return { error: "Could not start setup. Two-step sign-in may be switched off for this project (Supabase → Authentication → Multi-Factor)." };
  }
  return { setup: { factorId: data.id, qr: data.totp.qr_code, secret: data.totp.secret } };
}

export async function confirmMfaSetup(_prev: FormState, formData: FormData): Promise<FormState> {
  const ctx = await getAppContext();
  const code = String(formData.get("code") ?? "").replace(/\s/g, "");
  const factorId = String(formData.get("factorId") ?? "");
  if (!/^\d{6}$/.test(code)) return { error: "Enter the 6-digit code shown in your app." };
  const { error } = await ctx.supabase.auth.mfa.challengeAndVerify({ factorId, code });
  if (error) return { error: "That code is not valid. Check the time on your phone and try the current code." };
  revalidatePath("/app/settings/account");
  return { ok: true, message: "Two-step sign-in is on. You will be asked for a code each time you sign in." };
}

export async function removeMfa(_prev: FormState, formData: FormData): Promise<FormState> {
  const ctx = await getAppContext();
  const { error } = await ctx.supabase.auth.mfa.unenroll({ factorId: String(formData.get("factorId") ?? "") });
  if (error) return { error: "Could not switch it off. Sign in again with your code, then try once more." };
  revalidatePath("/app/settings/account");
  return { ok: true, message: "Two-step sign-in is off." };
}

/** Signs out every other browser and phone; this one stays signed in. */
export async function signOutOtherDevices(): Promise<FormState> {
  const ctx = await getAppContext();
  const { error } = await ctx.supabase.auth.signOut({ scope: "others" });
  if (error) return { error: "Could not sign out other devices." };
  return { ok: true, message: "Signed out everywhere else." };
}
