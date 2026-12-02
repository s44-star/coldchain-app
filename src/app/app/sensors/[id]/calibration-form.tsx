"use client";

import { useRouter } from "next/navigation";
import { useState } from "react";
import { Button } from "@/components/ui/button";
import { Callout } from "@/components/ui/callout";
import { Field, Input, Textarea } from "@/components/ui/form";
import { createClient } from "@/lib/supabase/client";
import { recordCalibration } from "../actions";

const TYPES = ["application/pdf", "image/jpeg", "image/png"];

/** Calibration record with an optional certificate uploaded straight to private storage. */
export function CalibrationForm({ companyId, sensorId, today }: { companyId: string; sensorId: string; today: string }) {
  const router = useRouter();
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const [saved, setSaved] = useState(false);

  async function submit(form: HTMLFormElement) {
    setError(null);
    setSaved(false);
    const data = new FormData(form);
    const file = data.get("certificate");
    let certificatePath = "";
    setBusy(true);
    if (file instanceof File && file.size > 0) {
      if (!TYPES.includes(file.type)) {
        setBusy(false);
        return setError("The certificate must be a PDF, JPEG or PNG.");
      }
      if (file.size > 10 * 1024 * 1024) {
        setBusy(false);
        return setError("Certificates can be up to 10 MB.");
      }
      const safe = file.name.replace(/[^A-Za-z0-9._-]+/g, "-").slice(-80) || "certificate";
      certificatePath = `${companyId}/${sensorId}/${crypto.randomUUID()}-${safe}`;
      const { error: uploadError } = await createClient()
        .storage.from("calibration-certificates")
        .upload(certificatePath, file, { contentType: file.type, upsert: false });
      if (uploadError) {
        setBusy(false);
        return setError("The certificate did not upload. Check your connection and try again.");
      }
    }
    const result = await recordCalibration({
      sensorId,
      calibratedOn: String(data.get("calibratedOn") ?? ""),
      technician: String(data.get("technician") ?? ""),
      reference: String(data.get("reference") ?? ""),
      tempOffset: String(data.get("tempOffset") || "0"),
      humidityOffset: String(data.get("humidityOffset") || "0"),
      nextDue: String(data.get("nextDue") ?? ""),
      notes: String(data.get("notes") ?? ""),
      certificatePath,
    });
    setBusy(false);
    if (!result.ok) return setError(result.error ?? "Could not save.");
    form.reset();
    setSaved(true);
    router.refresh();
  }

  return (
    <form
      className="grid gap-4 sm:grid-cols-2"
      onSubmit={(e) => {
        e.preventDefault();
        void submit(e.currentTarget);
      }}
    >
      {error ? (
        <div className="sm:col-span-2">
          <Callout tone="critical" title={error} />
        </div>
      ) : null}
      {saved ? (
        <p role="status" className="type-small text-ok sm:col-span-2">
          Calibration saved. New readings use the new offsets.
        </p>
      ) : null}
      <Field id="calibratedOn" label="Calibrated on">
        <Input id="calibratedOn" name="calibratedOn" type="date" defaultValue={today} max={today} required />
      </Field>
      <Field id="technician" label="Technician">
        <Input id="technician" name="technician" required maxLength={120} />
      </Field>
      <Field id="reference" label="Reference instrument" hint="Make, model and serial of the calibrated thermometer used.">
        <Input id="reference" name="reference" maxLength={200} />
      </Field>
      <Field id="nextDue" label="Next calibration due">
        <Input id="nextDue" name="nextDue" type="date" min={today} />
      </Field>
      <Field id="tempOffset" label="Temperature correction (°C)" hint="Added to every reading, for example -0.3 if the sensor reads 0.3 °C high.">
        <Input id="tempOffset" name="tempOffset" inputMode="decimal" defaultValue="0" />
      </Field>
      <Field id="humidityOffset" label="Humidity correction (%RH)">
        <Input id="humidityOffset" name="humidityOffset" inputMode="decimal" defaultValue="0" />
      </Field>
      <Field id="certificate" label="Certificate (optional)" hint="PDF or photo, up to 10 MB.">
        <Input id="certificate" name="certificate" type="file" accept="application/pdf,image/jpeg,image/png" />
      </Field>
      <Field id="notes" label="Notes">
        <Textarea id="notes" name="notes" rows={2} maxLength={2000} />
      </Field>
      <div className="sm:col-span-2">
        <Button type="submit" loading={busy}>
          Save calibration
        </Button>
      </div>
    </form>
  );
}
