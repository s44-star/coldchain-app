import type { Metadata } from "next";
import { PageHeader } from "@/components/app/page-header";
import { ActionForm } from "@/components/forms/action-form";
import { SubmitButton } from "@/components/forms/form-parts";
import { Input } from "@/components/ui/form";
import { Panel, PanelBody, PanelHeader } from "@/components/ui/panel";
import { updateAutomation } from "./actions";
import { getAppContext } from "@/lib/auth/context";
import { can } from "@/lib/auth/roles";
import { CompanyForm } from "./form";

export const metadata: Metadata = { title: "Company" };

export default async function CompanyPage() {
  const ctx = await getAppContext();
  const { data: c } = await ctx.supabase.from("companies").select("*").eq("id", ctx.company.companyId).single();
  if (!c) throw new Error("Company not found");

  return (
    <>
      <PageHeader title="Company" description="These details appear on your invoices and reports." />
      <Panel>
        <PanelBody className="py-6">
          <CompanyForm
            readOnly={!can.editCompany(ctx.role)}
            initial={{
              name: c.name,
              countryCode: c.country_code,
              vatNumber: c.vat_number ?? "",
              registrationNumber: c.registration_number ?? "",
              billingEmail: c.billing_email ?? "",
              addressLine1: c.address_line1 ?? "",
              addressLine2: c.address_line2 ?? "",
              city: c.city ?? "",
              postalCode: c.postal_code ?? "",
            }}
          />
        </PanelBody>
      </Panel>

      <Panel className="mt-6">
        <PanelHeader title="Alerts and automation" description="How hard ColdChain OS tries to reach your team. Nothing here switches equipment on or off." />
        <PanelBody>
          <ActionForm action={updateAutomation} hidden={{}} className="grid items-stretch gap-5">
            <div className="grid gap-1.5">
              <label htmlFor="escalationMinutes" className="type-small font-medium text-ink">
                Escalate unacknowledged alerts after
              </label>
              <div className="flex items-center gap-2">
                <Input
                  id="escalationMinutes"
                  name="escalationMinutes"
                  inputMode="numeric"
                  defaultValue={String(c.escalation_minutes)}
                  className="w-24"
                  disabled={!can.editCompany(ctx.role)}
                />
                <span className="type-small text-ink-muted">minutes</span>
              </div>
              <p className="type-caption text-ink-muted">
                If nobody acknowledges an alert in time, owners and admins are alerted again by e-mail and phone. 0 switches this off.
              </p>
            </div>
            <label className="flex items-start gap-3 type-small text-ink">
              <input type="checkbox" name="phoneAlerts" defaultChecked={c.phone_alerts} disabled={!can.editCompany(ctx.role)} className="mt-0.5 size-4 accent-[var(--primary)]" />
              <span>
                SMS or WhatsApp for critical alerts and escalations
                <span className="block type-caption text-ink-muted">
                  Sent to each person&apos;s mobile number under Your account, on the channel they choose.
                </span>
              </span>
            </label>
            <label className="flex items-start gap-3 type-small text-ink">
              <input type="checkbox" name="dailySummary" defaultChecked={c.daily_summary} disabled={!can.editCompany(ctx.role)} className="mt-0.5 size-4 accent-[var(--primary)]" />
              <span>
                Daily summary e-mail at 08:00
                <span className="block type-caption text-ink-muted">
                  Yesterday&apos;s minimum, maximum and average per zone, alerts raised and sensors offline. Goes to owners, admins and managers, in your first warehouse&apos;s time zone.
                </span>
              </span>
            </label>
            {can.editCompany(ctx.role) ? (
              <div>
                <SubmitButton pendingLabel="Saving">Save alert settings</SubmitButton>
              </div>
            ) : null}
          </ActionForm>
        </PanelBody>
      </Panel>
    </>
  );
}
