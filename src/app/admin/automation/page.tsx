import type { Metadata } from "next";
import Link from "next/link";
import { PageHeader } from "@/components/app/page-header";
import { Badge } from "@/components/ui/badge";
import { EmptyState } from "@/components/ui/empty-state";
import { Panel } from "@/components/ui/panel";
import { TBody, THead, Table, Td, Th, Tr } from "@/components/ui/table";
import { requirePlatformAdmin } from "@/lib/auth/admin";
import { formatDateTime } from "@/lib/format";

export const metadata: Metadata = { title: "Automation log" };

const LABELS: Record<string, string> = {
  sensors: "Offline sensors",
  maintenance: "Maintenance",
  escalations: "Escalations",
  auto_incidents: "Automatic incidents",
  daily_summaries: "Daily summaries",
  weekly_summaries: "Weekly summaries",
  readings_rolled_up: "Readings summarised",
  deliveries_pruned: "Old deliveries removed",
  runs_pruned: "Old log rows removed",
};

function dayAgo(): string {
  return new Date(Date.now() - 86_400_000).toISOString();
}

function summary(result: unknown): string {
  const entries = Object.entries((result ?? {}) as Record<string, unknown>).filter(([, v]) => v !== 0);
  if (!entries.length) return "Nothing to do";
  return entries.map(([k, v]) => `${LABELS[k] ?? k}: ${v === "error" ? "failed" : String(v)}`).join(" · ");
}

export default async function AutomationLogPage({ searchParams }: { searchParams: Promise<{ errors?: string }> }) {
  const { errors } = await searchParams;
  const { supabase } = await requirePlatformAdmin();
  let query = supabase
    .from("automation_runs")
    .select("id, job, started_at, finished_at, status, result, error")
    .order("started_at", { ascending: false })
    .limit(200);
  if (errors) query = query.eq("status", "error");
  const { data: runs } = await query;
  const { count: failed24h } = await supabase
    .from("automation_runs")
    .select("id", { count: "exact", head: true })
    .eq("status", "error")
    .gte("started_at", dayAgo());
  const last = runs?.find((r) => r.job === "sweeps");

  return (
    <>
      <PageHeader
        title="Automation log"
        description="Every scheduled run: checks every 5 minutes (offline sensors, maintenance, escalations, incidents, summaries) and the nightly clean-up. Kept for 30 days."
      />
      <div className="mb-6 flex flex-wrap items-center gap-3 type-small">
        <span className="text-ink">
          Last check:{" "}
          {last ? `${formatDateTime(last.started_at)}${last.status === "ok" ? "" : " (failed)"}` : "none recorded yet"}
        </span>
        <Badge tone={failed24h ? "critical" : "ok"}>{failed24h ? `${failed24h} failed in 24 h` : "No failures in 24 h"}</Badge>
        <Link href={errors ? "/admin/automation" : "/admin/automation?errors=1"} className="text-primary underline underline-offset-4">
          {errors ? "Show all runs" : "Show failures only"}
        </Link>
      </div>
      {runs?.length ? (
        <Panel>
          <Table caption="Automation runs">
            <THead>
              <tr>
                <Th>Started</Th>
                <Th>Job</Th>
                <Th>Status</Th>
                <Th className="text-right">Took</Th>
                <Th>Result</Th>
              </tr>
            </THead>
            <TBody>
              {runs.map((r) => (
                <Tr key={r.id}>
                  <Td className="whitespace-nowrap text-ink-muted">{formatDateTime(r.started_at)}</Td>
                  <Td>{r.job === "sweeps" ? "5-minute checks" : r.job === "housekeeping" ? "Nightly clean-up" : r.job}</Td>
                  <Td>
                    <Badge tone={r.status === "ok" ? "ok" : "critical"}>{r.status === "ok" ? "OK" : "Failed"}</Badge>
                  </Td>
                  <Td numeric>{`${Math.max(0, new Date(r.finished_at).getTime() - new Date(r.started_at).getTime())} ms`}</Td>
                  <Td className="min-w-64">
                    {summary(r.result)}
                    {r.error ? <span className="block whitespace-pre-line type-caption text-critical">{r.error}</span> : null}
                  </Td>
                </Tr>
              ))}
            </TBody>
          </Table>
        </Panel>
      ) : (
        <EmptyState title={errors ? "No failures" : "No runs recorded yet"}>
          Runs appear here once the database scheduler (pg_cron) is running.
        </EmptyState>
      )}
    </>
  );
}
