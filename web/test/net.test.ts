import test from "node:test";
import assert from "node:assert/strict";
import { netReason, NetStepError, stepFetch, hostOf } from "../api/_lib/net.js";
import { serverList, DEFAULT_SERVERS, normaliseState, AnisetteError } from "../api/_lib/anisette.js";
import { errMsg } from "../api/_lib/http.js";

const undici = (code: string) => Object.assign(new TypeError("fetch failed"), { cause: Object.assign(new Error("x"), { code }) });

test("netReason names the usual failures", () => {
  assert.equal(netReason(undici("UND_ERR_CONNECT_TIMEOUT")), "timed out");
  assert.equal(netReason(undici("ECONNREFUSED")), "connection refused");
  assert.equal(netReason(undici("ENOTFOUND")), "DNS lookup failed");
  assert.equal(netReason(undici("EBUSY")), "host unreachable");
  assert.equal(netReason(undici("SELF_SIGNED_CERT_IN_CHAIN")), "TLS certificate not trusted");
  assert.equal(netReason(Object.assign(new Error("The operation was aborted due to timeout"), { name: "TimeoutError" })), "timed out");
  assert.equal(netReason(undici("WEIRD")), "WEIRD");
});

test("errMsg no longer shows a raw undici code", () => {
  assert.equal(errMsg(undici("UND_ERR_CONNECT_TIMEOUT")), "Network request failed: timed out");
  assert.equal(errMsg(new NetStepError("ani.example.com", "the anisette server (v3)", "timed out")), "Couldn't reach the anisette server (v3) (ani.example.com): timed out");
});

test("stepFetch turns a failure into a NetStepError naming host and step", async () => {
  await assert.rejects(stepFetch(async () => { throw undici("UND_ERR_CONNECT_TIMEOUT"); }, "https://ani.example.com/v3/client_info", "the anisette server", 1000),
    (e: any) => e instanceof NetStepError && e.host === "ani.example.com" && /timed out/.test(e.message));
});

test("stepFetch aborts a hung request after the timeout", async () => {
  const hang = (_u: string, init: any) => new Promise<Response>((_, rej) => init.signal.addEventListener("abort", () => rej(init.signal.reason)));
  const t0 = Date.now();
  await assert.rejects(stepFetch(hang, "https://slow.example.com/", "x", 50), /timed out/);
  assert.ok(Date.now() - t0 < 1000);
});

test("serverList: ANISETTE_URL first, then last good, then defaults, no duplicates, bad entries dropped", () => {
  const l = serverList("https://mine.example.com/, junk, https://ani.xu30.top", "https://ani.stikstore.app/");
  assert.deepEqual(l.slice(0, 3), ["https://mine.example.com", "https://ani.xu30.top", "https://ani.stikstore.app"]);
  assert.equal(new Set(l).size, l.length);
  assert.ok(!l.includes("junk"));
  assert.deepEqual(serverList(undefined), DEFAULT_SERVERS);
});

test("normaliseState migrates the old single-server shape and keeps the identifier", () => {
  const n = normaliseState({ identifier: "abc", server: "https://ani.sidestore.io", adiPB: "PB" });
  assert.equal(n.identifier, "abc");
  assert.deepEqual(n.adiPB, { "ani.sidestore.io": "PB" });
  assert.deepEqual(normaliseState({ identifier: "abc", adiPB: { "a.b": "x" } }).adiPB, { "a.b": "x" });
  const fresh = normaliseState(null);
  assert.ok(fresh.identifier.length > 10 && Object.keys(fresh.adiPB!).length === 0);
});

test("AnisetteError lists each host", () => {
  const e = new AnisetteError([{ host: "a", message: "a (the anisette server (v3)): timed out" }, { host: "b", message: "b: timed out" }]);
  assert.match(e.message, /a \(the anisette server/);
  assert.match(e.message, /b: timed out/);
  assert.equal(hostOf("https://x.y/z"), "x.y");
});
