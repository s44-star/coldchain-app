"use client";

import { useActionState, useState, useTransition } from "react";
import { FormMessage, SubmitButton } from "@/components/forms/form-parts";
import { Button } from "@/components/ui/button";
import { Field, Input } from "@/components/ui/form";
import type { FormState } from "@/lib/validation";
import { confirmMfaSetup, removeMfa, signOutOtherDevices, startMfaSetup, type MfaSetup } from "./actions";

const initial: FormState = {};

/** Authenticator-app (TOTP) setup and removal, plus signing out other devices. */
export function MfaPanel({ enrolled, factorId, required }: { enrolled: boolean; factorId: string | null; required: boolean }) {
  const [setup, setSetup] = useState<MfaSetup>(null);
  const [startError, setStartError] = useState<string | null>(null);
  const [starting, startTransition] = useTransition();
  const [confirmState, confirmAction] = useActionState(confirmMfaSetup, initial);
  const [removeState, removeAction] = useActionState(removeMfa, initial);
  const [othersState, othersAction] = useActionState(signOutOtherDevices, initial);

  const done = confirmState.ok;

  return (
    <div className="grid gap-6">
      {enrolled || done ? (
        <div className="grid gap-3">
          <p className="type-small text-ink">
            Two-step sign-in is <strong>on</strong>. Each sign-in asks for a code from your authenticator app.
          </p>
          {done ? <FormMessage state={confirmState} /> : null}
          {enrolled && factorId && !required ? (
            <form action={removeAction} className="grid gap-2">
              <input type="hidden" name="factorId" value={factorId} />
              <FormMessage state={removeState} />
              <div>
                <SubmitButton variant="ghost" size="sm" pendingLabel="Switching off">
                  Switch off two-step sign-in
                </SubmitButton>
              </div>
            </form>
          ) : enrolled && required ? (
            <p className="type-caption text-ink-muted">Required for your role, so it cannot be switched off here.</p>
          ) : null}
        </div>
      ) : setup ? (
        <form action={confirmAction} className="grid gap-4">
          <input type="hidden" name="factorId" value={setup.factorId} />
          <ol className="grid gap-2 type-small text-ink">
            <li>1. Open Google Authenticator, Microsoft Authenticator or Authy on your phone.</li>
            <li>2. Add an account and scan this code, or type the setup key.</li>
            <li>3. Enter the 6-digit code the app shows.</li>
          </ol>
          {/* eslint-disable-next-line @next/next/no-img-element -- data URL from Supabase, not a remote image */}
          <img src={setup.qr} alt="QR code for your authenticator app" width={180} height={180} className="rounded-control bg-white p-2" />
          <p className="type-caption text-ink-muted break-all">
            Setup key: <span className="font-mono text-ink">{setup.secret}</span>
          </p>
          <FormMessage state={confirmState} />
          <Field id="mfa-code" label="6-digit code">
            <Input id="mfa-code" name="code" inputMode="numeric" autoComplete="one-time-code" maxLength={6} required className="w-40 tabular" />
          </Field>
          <div>
            <SubmitButton pendingLabel="Checking">Turn on two-step sign-in</SubmitButton>
          </div>
        </form>
      ) : (
        <div className="grid gap-3">
          <p className="type-small text-ink">
            Protect your account with a code from your phone in addition to your password.
            {required ? " Your role requires it." : ""}
          </p>
          {startError ? <p role="alert" className="type-caption text-critical">{startError}</p> : null}
          <div>
            <Button
              type="button"
              disabled={starting}
              onClick={() =>
                startTransition(async () => {
                  const result = await startMfaSetup();
                  setStartError(result.error ?? null);
                  if (result.setup) setSetup(result.setup);
                })
              }
            >
              {starting ? "Starting" : "Set up two-step sign-in"}
            </Button>
          </div>
        </div>
      )}

      <form action={othersAction} className="grid gap-2 border-t border-line pt-5">
        <p className="type-small text-ink">Lost a phone or used a shared computer?</p>
        <FormMessage state={othersState} />
        <div>
          <SubmitButton variant="secondary" size="sm" pendingLabel="Signing out">
            Sign out all other devices
          </SubmitButton>
        </div>
      </form>
    </div>
  );
}
