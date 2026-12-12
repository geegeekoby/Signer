import test from "node:test";
import assert from "node:assert/strict";
import { judgeRun, OVERALL_MS, NO_RUN_MS, NOT_STARTED_MS } from "../api/_lib/runwatch.js";

const id = "a".repeat(32), t0 = 1_000_000;
const job = (status = "queued") => ({ status, created: t0 - 1000, queuedAt: t0 });
const run = (o: any) => ({ id: 1, status: "completed", conclusion: "failure", display_title: "Sign " + id, ...o });

test("a failed run is reported with its reason", () => {
  assert.match(judgeRun(job(), id, [run({})], t0 + 5000, "the job never started: billing")!, /never started: billing/);
});
test("a cancelled run is a failure too", () => { assert.match(judgeRun(job("signing"), id, [run({ conclusion: "cancelled" })], t0 + 1)!, /cancelled/); });
test("a run for another job is ignored", () => {
  assert.equal(judgeRun(job(), id, [run({ display_title: "Sign " + "b".repeat(32) })], t0 + 10_000), null);
});
test("no run yet is fine at first, an error after 90s", () => {
  assert.equal(judgeRun(job(), id, [], t0 + 10_000), null);
  assert.match(judgeRun(job(), id, [], t0 + NO_RUN_MS + 1)!, /never created/);
});
test("a run still waiting for a runner is reported after 3 minutes", () => {
  const q = run({ status: "queued", conclusion: null });
  assert.equal(judgeRun(job(), id, [q], t0 + 60_000), null);
  assert.match(judgeRun(job(), id, [q], t0 + NOT_STARTED_MS + 1)!, /hasn't started/);
});
test("a run in progress is fine until the overall limit", () => {
  const p = run({ status: "in_progress", conclusion: null });
  assert.equal(judgeRun(job("signing"), id, [p], t0 + 5 * 60_000), null);
  assert.match(judgeRun(job("signing"), id, [p], t0 + OVERALL_MS + 1)!, /didn't finish/);
});
test("a successful run that never called back is reported after a grace period", () => {
  const s = run({ conclusion: "success", updated_at: new Date(t0).toISOString() });
  assert.equal(judgeRun(job("signing"), id, [s], t0 + 10_000), null);
  assert.match(judgeRun(job("signing"), id, [s], t0 + 60_000)!, /never reported back/);
});
test("GitHub unreachable: only the overall limit applies", () => {
  assert.equal(judgeRun(job(), id, null, t0 + 200_000), null);
  assert.match(judgeRun(job(), id, null, t0 + OVERALL_MS + 1)!, /didn't finish/);
});
test("finished jobs are never touched", () => { assert.equal(judgeRun({ ...job("done"), }, id, [run({})], t0 + OVERALL_MS * 2), null); });
