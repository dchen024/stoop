// Calls to our own database API, retried when Supabase fails to answer.
//
// On 2026-12-23 its gateway returned 520/525 pages for half an hour, each after ~40 s, so
// every try gets its own, much shorter time limit. Only use this for calls that are safe
// to repeat: a try whose reply was lost may still have gone in.
export const DB_RETRY_DELAYS_MS = [2_000, 5_000];
export const DB_TRY_MS = 12_000; // PostgREST cancels a statement after 8 s, so a longer wait is the gateway

// deno-lint-ignore no-explicit-any
export type DbResult = { data: any; error: { message: string; code?: string } | null; status: number };

// 0 is a network error or our own time limit. 5xx is the gateway, or Postgres timing out.
export function isRetryable(status: number): boolean {
  return status === 0 || status === 429 || status >= 500;
}

// Gateway errors arrive as a whole HTML page. Keep the status page and Sentry readable.
export function describeDbError(what: string, r: DbResult): string {
  const message = r.error?.message.trim() ?? "";
  if (message.startsWith("<")) return `${what}: Supabase API returned ${r.status}`;
  return `${what}: ${message || `status ${r.status}`}`;
}

export async function callDb(
  call: (signal: AbortSignal) => PromiseLike<DbResult>,
  left: () => number,
  delays: number[] = DB_RETRY_DELAYS_MS,
): Promise<DbResult> {
  for (let attempt = 0;; attempt++) {
    const r = await call(AbortSignal.timeout(Math.max(1_000, Math.min(DB_TRY_MS, left()))));
    if (!r.error || !isRetryable(r.status) || attempt >= delays.length) return r;
    if (left() < delays[attempt] + DB_TRY_MS) return r;
    await new Promise((resolve) => setTimeout(resolve, delays[attempt]));
  }
}
