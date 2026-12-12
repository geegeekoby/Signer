import test from "node:test";
import assert from "node:assert/strict";
import { decideRunnerPost, validIpaUrl } from "../api/_lib/runnerpost.js";
import { judgeRun } from "../api/_lib/runwatch.js";

const id = "da2c2726e39f709bea524e991b153648";
const url = "https://ncehpqs02jn8fa9f.public.blob.vercel-storage.com/signed/" + id + "/a1b2c3d4e5f6a7b8/app.ipa";

test("URL validation", () => {
  assert.ok(validIpaUrl(id, url));
  assert.ok(!validIpaUrl(id, url.replace(id, "0".repeat(32))));
  assert.ok(!validIpaUrl(id, "http://ncehpqs02jn8fa9f.public.blob.vercel-storage.com/signed/" + id + "/x/app.ipa"));
  assert.ok(!validIpaUrl(id, "https://evil.example.com/signed/" + id + "/x/app.ipa"));
  assert.ok(!validIpaUrl(id, undefined));
});
test("success is accepted when the record says signing, queued (stale read) or failed (watchdog)", () => {
  for (const status of ["signing", "queued", "failed"]) assert.deepEqual(decideRunnerPost({ status }, id, { url }), { action: "succeed", url });
});
test("an error report fails a live job, but never overwrites done or an earlier failure", () => {
  assert.equal(decideRunnerPost({ status: "signing" }, id, { error: "boom" }).action, "fail");
  assert.equal(decideRunnerPost({ status: "done" }, id, { error: "boom" }).action, "ack");
  assert.equal(decideRunnerPost({ status: "failed" }, id, { error: "boom" }).action, "ack");
});
test("a duplicate success after done is acknowledged without redoing anything", () => { assert.equal(decideRunnerPost({ status: "done" }, id, { url }).action, "ack"); });
test("unknown job or a job still preparing is rejected", () => {
  assert.equal(decideRunnerPost(null, id, { url }).action, "reject");
  assert.equal(decideRunnerPost({ status: "preparing" }, id, { url }).action, "reject");
});
test("a bad URL with no error is treated as a failure, not a success", () => { assert.equal(decideRunnerPost({ status: "signing" }, id, { url: "https://x/y" }).action, "fail"); });

// The exact sequence from run 48918242778, with a stale read at the callback.
test("dispatch, runner GET, polls, then success with a STALE 'queued' read still ends done", () => {
  const t0 = 1_000_000;
  let rec: any = { status: "queued", created: t0 - 20_000, queuedAt: t0 };
  const stale = { ...rec };                                          // what a lagging read returns
  const runInProgress = [{ id: 1, status: "in_progress", conclusion: null, display_title: "Sign " + id }];
  assert.equal(judgeRun(rec, id, [], t0 + 5_000), null);              // poll: GitHub's list doesn't show the run yet
  rec = { ...rec, status: "signing", pathname: "signed/" + id + "/a1b2c3d4e5f6a7b8/app.ipa" }; // runner GET
  assert.equal(judgeRun(rec, id, runInProgress, t0 + 20_000), null);  // poll: run in progress is healthy
  assert.equal(judgeRun(rec, id, runInProgress, t0 + 45_000), null);
  const d = decideRunnerPost(stale, id, { url });                     // runner POST sees the stale record
  assert.equal(d.action, "succeed");
  rec = { ...rec, status: "done" };
  assert.equal(decideRunnerPost(rec, id, { error: "Signing failed on GitHub Actions" }).action, "ack"); // Report failure can't undo it
  assert.equal(judgeRun(rec, id, [{ ...runInProgress[0], status: "completed", conclusion: "failure" }], t0 + 60_000), null); // nor can the watchdog
});
test("a watchdog failure is reversed by a late valid success", () => {
  const failed = { status: "failed" };
  assert.equal(decideRunnerPost(failed, id, { url }).action, "succeed");
});
