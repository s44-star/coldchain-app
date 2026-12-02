import { describe, expect, it, vi } from "vitest";

vi.mock("server-only", () => ({}));

describe("alert e-mail", () => {
  it("escapes content and links to the alert", async () => {
    vi.stubEnv("NEXT_PUBLIC_SITE_URL", "https://app.example.com");
    const { renderAlertEmail } = await import("@/lib/delivery");
    const { html, text } = renderAlertEmail("[Critical] Chiller <A> above 8 °C", "9 °C recorded\n\n/app/alerts/123");
    expect(html).toContain("Chiller &lt;A&gt;");
    expect(html).not.toContain("<A>");
    expect(html).toContain('href="https://app.example.com/app/alerts/123"');
    expect(text).toContain("Open the alert: https://app.example.com/app/alerts/123");
    vi.unstubAllEnvs();
  });

  it("never links outside the app", async () => {
    const { renderAlertEmail } = await import("@/lib/delivery");
    expect(renderAlertEmail("x", "msg\n\nhttps://evil.example").text).not.toContain("evil.example");
  });
});

describe("daily summary and phone text", () => {
  it("keeps line breaks of a summary and links to reports", async () => {
    vi.stubEnv("NEXT_PUBLIC_SITE_URL", "https://app.example.com");
    const { renderAlertEmail } = await import("@/lib/delivery");
    const { html, text } = renderAlertEmail("Daily summary", "Yesterday:\n\n• Hub / Chiller: min 2 °C\n\nAlerts raised: 0\n\n/app/reports");
    expect(text).toContain("• Hub / Chiller: min 2 °C");
    expect(text).toContain("Open reports: https://app.example.com/app/reports");
    expect(html).toContain("white-space:pre-line");
    vi.unstubAllEnvs();
  });

  it("builds a short phone message with the alert link", async () => {
    vi.stubEnv("NEXT_PUBLIC_SITE_URL", "https://app.example.com");
    const { renderPhoneText } = await import("@/lib/delivery");
    const msg = renderPhoneText("Critical: Chiller A above 8 °C", "/app/alerts/42");
    expect(msg.text).toBe("ColdChain OS: Critical: Chiller A above 8 °C. https://app.example.com/app/alerts/42");
    expect(renderPhoneText("x", "https://evil.example").link).toBe("https://app.example.com/app/alerts");
    vi.unstubAllEnvs();
  });
});
