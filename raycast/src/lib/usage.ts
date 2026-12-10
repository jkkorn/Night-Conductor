import { execFile } from "child_process";
import { promisify } from "util";

const execFileAsync = promisify(execFile);
const KEYCHAIN_TIMEOUT_MS = 20_000;
const KEYCHAIN_OUTPUT_BYTES = 256 * 1024;
const USAGE_TIMEOUT_MS = 30_000;
const USAGE_RESPONSE_BYTES = 256 * 1024;

export interface Usage {
  // Claude may retire this window and return null. Null is not zero usage.
  fiveHour: number | null;
  weekly: number;
  fiveHourResetsAt?: string;
  weeklyResetsAt?: string;
}

async function readToken(): Promise<string> {
  const { stdout } = await execFileAsync(
    "/usr/bin/security",
    ["find-generic-password", "-s", "Claude Code-credentials", "-w"],
    {
      timeout: KEYCHAIN_TIMEOUT_MS,
      killSignal: "SIGKILL",
      maxBuffer: KEYCHAIN_OUTPUT_BYTES,
    },
  );
  let creds: { claudeAiOauth?: { accessToken?: string } };
  try {
    creds = JSON.parse(stdout);
  } catch {
    // JSON.parse's message quotes the input, which here is the credential.
    // Say nothing about the contents.
    throw new Error(
      "Claude credentials in the Keychain are not in the expected format",
    );
  }
  const token = creds?.claudeAiOauth?.accessToken;
  if (typeof token !== "string" || token.length === 0)
    throw new Error("No Claude credentials found (is Claude Code logged in?)");
  return token;
}

function boundedPercent(value: unknown): number | null {
  if (typeof value !== "number" || !Number.isFinite(value)) return null;
  return Math.min(100, Math.max(0, value));
}

function parseUsagePayload(payload: unknown): Usage {
  if (
    payload === null ||
    typeof payload !== "object" ||
    Array.isArray(payload)
  ) {
    throw new Error("Usage endpoint returned an unexpected payload");
  }

  const response = payload as Record<string, unknown>;
  const weeklyWindow = response.seven_day;
  if (
    weeklyWindow === null ||
    typeof weeklyWindow !== "object" ||
    Array.isArray(weeklyWindow)
  ) {
    throw new Error("Usage endpoint returned a malformed weekly payload");
  }
  const weeklyRecord = weeklyWindow as Record<string, unknown>;
  const weekly = boundedPercent(weeklyRecord.utilization);
  if (weekly === null)
    throw new Error("Usage endpoint returned a malformed weekly payload");

  let fiveHour: number | null = null;
  const fiveHourWindow = response.five_hour;
  if (
    fiveHourWindow !== null &&
    typeof fiveHourWindow === "object" &&
    !Array.isArray(fiveHourWindow)
  ) {
    fiveHour = boundedPercent(
      (fiveHourWindow as Record<string, unknown>).utilization,
    );
  }

  const fiveHourRecord = fiveHourWindow as
    | Record<string, unknown>
    | null
    | undefined;
  return {
    fiveHour,
    weekly,
    fiveHourResetsAt:
      typeof fiveHourRecord?.resets_at === "string"
        ? fiveHourRecord.resets_at
        : undefined,
    weeklyResetsAt:
      typeof weeklyRecord.resets_at === "string"
        ? weeklyRecord.resets_at
        : undefined,
  };
}

async function readResponseBody(response: Response): Promise<string> {
  const contentLength = response.headers.get("content-length");
  if (contentLength !== null) {
    const length = Number(contentLength);
    if (Number.isFinite(length) && length > USAGE_RESPONSE_BYTES) {
      throw new Error("Usage endpoint response is too large");
    }
  }

  // A stream bound protects us when the server omits Content-Length or keeps
  // sending a never-ending body. Raycast's fetch normally exposes body, but
  // the fallback keeps this helper compatible with lightweight test doubles.
  if (!response.body) {
    const text = await response.text();
    if (new TextEncoder().encode(text).byteLength > USAGE_RESPONSE_BYTES) {
      throw new Error("Usage endpoint response is too large");
    }
    return text;
  }

  const reader = response.body.getReader();
  const decoder = new TextDecoder();
  let total = 0;
  let text = "";
  try {
    while (true) {
      const { done, value } = await reader.read();
      if (done) break;
      total += value.byteLength;
      if (total > USAGE_RESPONSE_BYTES) {
        void reader.cancel().catch(() => undefined);
        throw new Error("Usage endpoint response is too large");
      }
      text += decoder.decode(value, { stream: true });
    }
    return text + decoder.decode();
  } finally {
    reader.releaseLock();
  }
}

export async function fetchUsage(): Promise<Usage> {
  const token = await readToken();
  const controller = new AbortController();
  const timeout = setTimeout(() => controller.abort(), USAGE_TIMEOUT_MS);
  try {
    const res = await fetch("https://api.anthropic.com/api/oauth/usage", {
      headers: {
        Authorization: `Bearer ${token}`,
        "anthropic-beta": "oauth-2025-04-20",
      },
      signal: controller.signal,
    });
    if (!res.ok) throw new Error(`Usage endpoint returned ${res.status}`);
    return parseUsagePayload(
      JSON.parse(await readResponseBody(res)) as unknown,
    );
  } finally {
    clearTimeout(timeout);
  }
}

export function usageColor(pct: number): string {
  if (pct < 60) return "#34c759"; // green
  if (pct < 85) return "#ff9500"; // amber
  return "#ff3b30"; // red
}
