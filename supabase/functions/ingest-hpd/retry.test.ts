// deno test supabase/functions/ingest-hpd/retry.test.ts
import { assertEquals } from "jsr:@std/assert@1";
import { callDb, type DbResult, describeDbError, isRetryable } from "./retry.ts";

const ok: DbResult = { data: 1, error: null, status: 200 };
const fail = (status: number, message = "x"): DbResult => ({ data: null, error: { message }, status });
const plenty = () => 100_000;

function script(...results: DbResult[]) {
  const s = { calls: 0, call: () => Promise.resolve(results[Math.min(s.calls++, results.length - 1)]) };
  return s;
}

Deno.test("retries gateway errors, network errors and timeouts until one works", async () => {
  const s = script(fail(520), fail(0), ok);
  assertEquals(await callDb(s.call, plenty, [1, 1]), ok);
  assertEquals(s.calls, 3);
});

Deno.test("gives up after the last delay and returns the error", async () => {
  const s = script(fail(525));
  assertEquals((await callDb(s.call, plenty, [1, 1])).status, 525);
  assertEquals(s.calls, 3);
});

Deno.test("does not retry a request the database rejected", async () => {
  const s = script(fail(400), ok);
  assertEquals((await callDb(s.call, plenty, [1, 1])).status, 400);
  assertEquals(s.calls, 1);
});

Deno.test("does not start a retry it has no time for", async () => {
  const s = script(fail(520), ok);
  assertEquals((await callDb(s.call, () => 5_000, [1, 1])).status, 520);
  assertEquals(s.calls, 1);
});

Deno.test("each try gets a time limit", async () => {
  let aborted = false;
  const hang = (signal: AbortSignal) =>
    new Promise<DbResult>((resolve) => signal.addEventListener("abort", () => (aborted = true, resolve(fail(0)))));
  await callDb(hang, () => 0, [1]);
  assertEquals(aborted, true);
});

Deno.test("isRetryable", () => {
  assertEquals([0, 429, 500, 520, 525].map(isRetryable), [true, true, true, true, true]);
  assertEquals([200, 400, 401, 404, 409].map(isRetryable), [false, false, false, false, false]);
});

Deno.test("describeDbError replaces an HTML page with its status", () => {
  assertEquals(describeDbError("saving a page", fail(520, "<!DOCTYPE html>\n<html>")), "saving a page: Supabase API returned 520");
  assertEquals(describeDbError("saving a page", fail(500, "canceling statement")), "saving a page: canceling statement");
  assertEquals(describeDbError("saving a page", fail(0, "")), "saving a page: status 0");
});
