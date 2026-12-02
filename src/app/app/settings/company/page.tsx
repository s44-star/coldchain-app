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
  const editable = can.editCompany(ctx.role);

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
          <ActionForm action={updateAutomation} hidden={{}} className="grid items-stretch gap-6">
            <NumberSetting
              name="escalationMinutes"
              label="Escalation 1: alert owners and admins again after"
              unit="minutes"
              value={c.escalation_minutes}
              hint="If nobody acknowledges an alert, owners and admins are alerted again by e-mail and phone. 0 switches escalation off."
              disabled={!editable}
            />
            <NumberSetting
              name="escalationLevel2Minutes"
              label="Escalation 2: alert the whole team after"
              unit="minutes"
              value={c.escalation_level2_minutes}
              hint="Managers and operators too. Must be later than escalation 1. 0 switches it off."
              disabled={!editable}
            />
            <NumberSetting
              name="autoIncidentMinutes"
              label="Open an incident automatically for a critical alert unresolved after"
              unit="minutes"
              value={c.auto_incident_minutes}
              hint="The incident records the alert, the readings received since and who acknowledged it, so the investigation starts on time. 0 switches it off."
              disabled={!editable}
            />
            <NumberSetting
              name="reminderDays"
              label="Remind about maintenance before the due date"
              unit="days"
              value={c.maintenance_reminder_days}
              hint="Overdue tasks are always flagged. 0 switches the early reminder off."
              disabled={!editable}
            />
            <NumberSetting
              name="incidentHours"
              label="Tell owners and admins when an open incident has no update for"
              unit="hours"
              value={c.incident_escalation_hours}
              hint="Warning and critical incidents. A status change or comment resets the clock. 0 switches it off."
              disabled={!editable}
            />
            <Toggle
              name="requireMfa"
              checked={c.require_mfa_for_admins}
              disabled={!editable}
              label="Require two-step sign-in for owners and admins"
              hint="Owners and admins must set up an authenticator app before using ColdChain OS. Set yours up first under Your account."
            />
            <Toggle
              name="routeAlertsByWarehouse"
              checked={c.route_alerts_by_warehouse}
              disabled={!editable}
              label="Send alerts only to each warehouse's team"
              hint="Owners and admins still get everything. Managers and operators get alerts only for warehouses they manage or are on the alert team of (set on each warehouse page)."
            />
            <Toggle
              name="trendWarnings"
              checked={c.trend_warnings}
              disabled={!editable}
              label="Early warnings from trends"
              hint="Warns when temperature or humidity is moving steadily towards a limit and would cross it within an hour, based on the last hour of actual readings."
            />
            <Toggle
              name="phoneAlerts"
              checked={c.phone_alerts}
              disabled={!editable}
              label="SMS or WhatsApp for critical alerts and escalations"
              hint="Sent to each person's mobile number under Your account, on the channel they choose."
            />
            <Toggle
              name="dailySummary"
              checked={c.daily_summary}
              disabled={!editable}
              label="Daily summary e-mail at 08:00"
              hint="Yesterday's minimum, maximum and average per zone, alerts raised and sensors offline. Owners, admins and managers, in your first warehouse's time zone."
            />
            <Toggle
              name="weeklySummary"
              checked={c.weekly_summary}
              disabled={!editable}
              label="Weekly summary e-mail, Mondays at 08:00"
              hint="The past week per zone with the share of readings outside the limits, alerts by type, incidents and maintenance."
            />
            <Toggle
              name="monthlyReport"
              checked={c.monthly_report}
              disabled={!editable}
              label="Monthly compliance report e-mail, on the 1st at 08:00"
              hint="Per warehouse: share of readings within limits, excursions and time to acknowledge, incidents, maintenance done on time, calibration overdue. Simulated readings are not counted."
            />
            {editable ? (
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

function NumberSetting({
  name,
  label,
  unit,
  value,
  hint,
  disabled,
}: {
  name: string;
  label: string;
  unit: string;
  value: number;
  hint: string;
  disabled: boolean;
}) {
  return (
    <div className="grid gap-1.5">
      <label htmlFor={name} className="type-small font-medium text-ink">
        {label}
      </label>
      <div className="flex items-center gap-2">
        <Input id={name} name={name} inputMode="numeric" defaultValue={String(value)} className="w-24" disabled={disabled} aria-describedby={`${name}-hint`} />
        <span className="type-small text-ink-muted">{unit}</span>
      </div>
      <p id={`${name}-hint`} className="type-caption text-ink-muted">
        {hint}
      </p>
    </div>
  );
}

function Toggle({ name, checked, disabled, label, hint }: { name: string; checked: boolean; disabled: boolean; label: string; hint: string }) {
  return (
    <label className="flex items-start gap-3 type-small text-ink">
      <input type="checkbox" name={name} defaultChecked={checked} disabled={disabled} className="mt-0.5 size-4 accent-[var(--primary)]" />
      <span>
        {label}
        <span className="block type-caption text-ink-muted">{hint}</span>
      </span>
    </label>
  );
}
