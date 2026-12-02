import "server-only";

import type { SupabaseClient } from "@supabase/supabase-js";
import type { Database } from "@/types/database";

export type MfaStatus = {
  /** A verified authenticator-app factor exists. */
  enrolled: boolean;
  factorId: string | null;
  /** This session has passed the second step. */
  verified: boolean;
};

/** Two-step (TOTP) status of the signed-in user. No secrets leave this function. */
export async function getMfaStatus(supabase: SupabaseClient<Database>): Promise<MfaStatus> {
  const [{ data: aal }, { data: factors }] = await Promise.all([
    supabase.auth.mfa.getAuthenticatorAssuranceLevel(),
    supabase.auth.mfa.listFactors(),
  ]);
  const factor = factors?.totp?.find((f) => f.status === "verified") ?? null;
  return { enrolled: Boolean(factor), factorId: factor?.id ?? null, verified: aal?.currentLevel === "aal2" };
}

/** Super admins must use two-step sign-in unless ADMIN_MFA_REQUIRED=false. */
export function adminMfaRequired(): boolean {
  return process.env.ADMIN_MFA_REQUIRED !== "false";
}
