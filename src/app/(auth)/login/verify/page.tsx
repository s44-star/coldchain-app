import type { Metadata } from "next";
import { redirect } from "next/navigation";
import { getSession } from "@/lib/auth/context";
import { getMfaStatus } from "@/lib/auth/mfa";
import { safeNext } from "@/lib/validation";
import { signOut } from "../../actions";
import { MfaVerifyForm } from "../../forms";

export const metadata: Metadata = { title: "Two-step sign-in" };

export default async function VerifyPage({ searchParams }: { searchParams: Promise<{ next?: string }> }) {
  const next = safeNext((await searchParams).next);
  const session = await getSession();
  if (!session) redirect(`/login?next=${encodeURIComponent(next)}`);
  const mfa = await getMfaStatus(session.supabase);
  if (!mfa.enrolled || mfa.verified) redirect(next);

  return (
    <div className="grid gap-8">
      <div className="grid gap-2">
        <h1 className="type-h1 text-ink">Enter your sign-in code</h1>
        <p className="type-body text-ink-muted">
          Open your authenticator app (Google Authenticator, Microsoft Authenticator, Authy) and enter the 6-digit code for
          ColdChain OS.
        </p>
      </div>
      <MfaVerifyForm next={next} />
      <form action={signOut}>
        <button type="submit" className="type-small text-primary underline underline-offset-4">
          Use a different account
        </button>
      </form>
      <p className="type-caption text-ink-muted">
        Lost your phone? Ask your company owner, or e-mail ceo@lexconv.com from your account address to reset two-step sign-in.
      </p>
    </div>
  );
}
