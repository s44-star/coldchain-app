"use client";

import { useActionState } from "react";
import { FormMessage, SubmitButton } from "@/components/forms/form-parts";
import { Field, Input, Select, describedBy } from "@/components/ui/form";
import type { FormState } from "@/lib/validation";
import { changePassword, updateProfile } from "./actions";

export function ProfileForm({
  fullName,
  phone,
  email,
  emailAlerts,
  dailySummary,
  weeklySummary,
  monthlyReport,
  phoneChannel,
}: {
  fullName: string;
  phone: string;
  email: string;
  emailAlerts: boolean;
  dailySummary: boolean;
  weeklySummary: boolean;
  monthlyReport: boolean;
  phoneChannel: string;
}) {
  const [state, action] = useActionState(updateProfile, {} as FormState);
  const e = state.fieldErrors ?? {};
  return (
    <form action={action} className="grid gap-5" noValidate>
      <FormMessage state={state} />
      <Field id="account-email" label="E-mail" hint="Used to sign in. Contact support to change it.">
        <Input id="account-email" value={email} readOnly disabled aria-describedby="account-email-hint" />
      </Field>
      <Field id="fullName" label="Full name" error={e.fullName}>
        <Input
          id="fullName"
          name="fullName"
          autoComplete="name"
          defaultValue={state.values?.fullName ?? fullName}
          aria-invalid={!!e.fullName}
          aria-describedby={describedBy("fullName", null, e.fullName)}
        />
      </Field>
      <Field id="phone" label="Mobile number" hint="With country code, for example +91 98765 43210. Used for critical alerts." error={e.phone}>
        <Input
          id="phone"
          name="phone"
          type="tel"
          autoComplete="tel"
          defaultValue={state.values?.phone ?? phone}
          aria-invalid={!!e.phone}
          aria-describedby={describedBy("phone", "hint", e.phone)}
        />
      </Field>
      <Field id="phoneChannel" label="Critical alerts on my phone by" hint="Only critical alerts and alerts nobody acknowledged. Your company can switch phone alerts off.">
        <Select id="phoneChannel" name="phoneChannel" defaultValue={phoneChannel} aria-describedby="phoneChannel-hint">
          <option value="whatsapp">WhatsApp</option>
          <option value="sms">SMS</option>
          <option value="off">Don&apos;t send to my phone</option>
        </Select>
      </Field>
      <label className="flex items-start gap-3 type-small text-ink">
        <input type="checkbox" name="emailAlerts" defaultChecked={emailAlerts} className="mt-0.5 size-4 accent-[var(--primary)]" />
        <span>
          E-mail me when an alert is raised
          <span className="block type-caption text-ink-muted">Viewers never receive alert e-mails.</span>
        </span>
      </label>
      <label className="flex items-start gap-3 type-small text-ink">
        <input type="checkbox" name="dailySummary" defaultChecked={dailySummary} className="mt-0.5 size-4 accent-[var(--primary)]" />
        <span>
          Daily summary e-mail
          <span className="block type-caption text-ink-muted">Owners, admins and managers only, at 08:00.</span>
        </span>
      </label>
      <label className="flex items-start gap-3 type-small text-ink">
        <input type="checkbox" name="weeklySummary" defaultChecked={weeklySummary} className="mt-0.5 size-4 accent-[var(--primary)]" />
        <span>
          Weekly summary e-mail
          <span className="block type-caption text-ink-muted">Mondays at 08:00: the past week per zone, alerts, incidents and maintenance.</span>
        </span>
      </label>
      <label className="flex items-start gap-3 type-small text-ink">
        <input type="checkbox" name="monthlyReport" defaultChecked={monthlyReport} className="mt-0.5 size-4 accent-[var(--primary)]" />
        <span>
          Monthly compliance report e-mail
          <span className="block type-caption text-ink-muted">On the 1st: last month per warehouse, for audits.</span>
        </span>
      </label>
      <div>
        <SubmitButton pendingLabel="Saving">Save details</SubmitButton>
      </div>
    </form>
  );
}

export function PasswordForm() {
  const [state, action] = useActionState(changePassword, {} as FormState);
  const e = state.fieldErrors ?? {};
  return (
    <form action={action} className="grid gap-5" noValidate>
      <FormMessage state={state} />
      <Field id="password" label="New password" hint="At least 10 characters." error={e.password}>
        <Input
          id="password"
          name="password"
          type="password"
          autoComplete="new-password"
          aria-invalid={!!e.password}
          aria-describedby={describedBy("password", "hint", e.password)}
        />
      </Field>
      <Field id="confirm" label="Repeat new password" error={e.confirm}>
        <Input
          id="confirm"
          name="confirm"
          type="password"
          autoComplete="new-password"
          aria-invalid={!!e.confirm}
          aria-describedby={describedBy("confirm", null, e.confirm)}
        />
      </Field>
      <div>
        <SubmitButton pendingLabel="Changing">Change password</SubmitButton>
      </div>
    </form>
  );
}
