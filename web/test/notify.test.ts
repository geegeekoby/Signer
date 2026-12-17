import test from "node:test";
import assert from "node:assert/strict";
process.env.SIGNER_SECRET ||= "test-secret-test-secret-test-secret";
const { newPairCode, normaliseCode, isDevice, newDeviceToken, isCloudSupported, freshCloudEvents, ingestKind } = await import("../api/_lib/notify.js");
const { sanitizeRecipe, responseDigest, interpretReplay, checkState, describeCheck, applyCapture, publicHttps } = await import("../api/_lib/recipe.js");

const ALPHABET = "ABCDEFGHJKMNPQRSTUVWXYZ23456789";

test("pairing codes are 8 characters from an unambiguous alphabet", () => {
  for (let i = 0; i < 30; i++) {
    const code = newPairCode();
    assert.equal(code.length, 8);
    assert.match(code, /^[ABCDEFGHJKMNPQRSTUVWXYZ23456789]{8}$/);
    for (const bad of ["0", "O", "1", "I", "L"]) assert.equal(code.includes(bad), false);
  }
  assert.equal(ALPHABET.length, 31);
});

test("pairing codes ignore spaces and letter case", () => {
  assert.equal(normaliseCode("ab cd-efgh"), "ABCDEFGH");
  assert.equal(normaliseCode("  hk 23 "), "HK23");
  assert.equal(normaliseCode(""), "");
});

test("Cloud account checking stays Instagram-only, and any other app can still post alerts", () => {
  assert.equal(isCloudSupported("com.burbn.instagram"), true);
  assert.equal(isCloudSupported("com.burbn.instagram.8NV9D4GF7J"), true);
  assert.equal(isCloudSupported("com.example.notes"), false);
  assert.equal(isCloudSupported(""), false);
  assert.equal(isCloudSupported(null), false);
  assert.equal(ingestKind("com.burbn.instagram", { sessionid: "abc" }), "session");
  assert.equal(ingestKind("com.example.notes", { sessionid: "abc" }), "reject");
  assert.equal(ingestKind("com.example.notes", { events: [{ title: "Hi", body: "There" }] }), "events");
  assert.equal(ingestKind("com.burbn.instagram", {}), "reject");
  assert.equal(ingestKind("", { events: [{ title: "Hi" }] }), "reject");
});

test("posted alerts are sent once, and a reused id with new text is sent again", () => {
  const first = freshCloudEvents(undefined, [
    { id: "1", title: "Ada", body: "Hello" },
    { id: "2", title: " ", body: " " },
    { title: "", body: "" },
  ]);
  assert.equal(first.fresh.length, 1);
  assert.equal(first.fresh[0].title, "Ada");
  assert.equal(first.fresh[0].body, "Hello");
  const again = freshCloudEvents(first.delivered, [{ id: "1", title: "Ada", body: "Hello" }, { id: "1", title: "Ada", body: "Again" }]);
  assert.deepEqual(again.fresh.map(e => e.body), ["Again"]);
  const capped = freshCloudEvents(undefined, Array.from({ length: 250 }, (_, i) => ({ id: String(i), title: "t", body: String(i) })));
  assert.equal(capped.delivered.length, 200);
  assert.equal(capped.fresh.length, 250);
});

const inbox = (extra = {}) => sanitizeRecipe({
  url: "https://api.example.com/v1/inbox?limit=20",
  method: "GET",
  headers: { Authorization: "Bearer tok", Accept: "application/json", "X-Password": "nope" },
  ...extra,
});

test("the Instagram checker stays Instagram-only", () => {
  assert.equal(isCloudSupported("com.burbn.instagram"), true);
  assert.equal(isCloudSupported("com.burbn.instagram.8NV9D4GF7J"), true);
  assert.equal(isCloudSupported("com.example.chat"), false);
  assert.equal(isCloudSupported(""), false);
  assert.equal(isCloudSupported(null), false);
});

test("a check recipe keeps the session header and drops passwords, private URLs, and writes", () => {
  const ok = inbox({ cookies: [{ name: "sid", domain: ".example.com", path: "/", value: "abc" }] });
  assert.ok(ok);
  assert.equal(ok.recipe.headers.Authorization, "Bearer tok");
  assert.equal(ok.recipe.headers["X-Password"], undefined);
  assert.equal(ok.recipe.cookies[0].name, "sid");
  assert.equal(ok.recipe.cookies[0].value, undefined);
  assert.equal(sanitizeRecipe({ url: "http://api.example.com/inbox", method: "GET", headers: { Authorization: "Bearer t" } }), null);
  assert.equal(sanitizeRecipe({ url: "https://127.0.0.1/inbox", method: "GET", headers: { Cookie: "a=b" } }), null);
  assert.equal(sanitizeRecipe({ url: "https://192.168.1.5/inbox", method: "GET", headers: { Cookie: "a=b" } }), null);
  assert.equal(sanitizeRecipe({ url: "https://10.1.2.3/inbox", method: "GET", headers: { Cookie: "a=b" } }), null);
  assert.equal(sanitizeRecipe({ url: "https://169.254.169.254/latest", method: "GET", headers: { Cookie: "a=b" } }), null);
  assert.equal(publicHttps("https://user:pass@api.example.com/inbox"), false);
  assert.equal(sanitizeRecipe({ url: "https://api.example.com/v1/login", method: "POST", headers: { Cookie: "a=b" }, body: "{\"password\":\"secret\"}" }), null);
  assert.equal(sanitizeRecipe({ url: "https://api.example.com/v1/messages/send", method: "POST", headers: { Authorization: "Bearer t" }, body: "{\"text\":\"hi\"}" }), null);
  const basic = sanitizeRecipe({ url: "https://api.example.com/v1/inbox", method: "GET", headers: { Authorization: "Basic dXNlcjpwYXNz", Cookie: "sid=1" } });
  assert.equal(basic.recipe.headers.Authorization, undefined);
  assert.equal(basic.recipe.headers.Cookie, "sid=1");
  assert.equal(sanitizeRecipe({ url: "https://api.example.com/v1/inbox", method: "GET", headers: { Accept: "application/json" } }), null);
  const again = inbox();
  assert.equal(ok.key, again.key);
  const rotated = sanitizeRecipe({ url: "https://api.example.com/v1/inbox?limit=20", method: "GET", headers: { Authorization: "Bearer next" } });
  assert.notEqual(ok.key, rotated.key);
});

test("a digest ignores timestamps and changes when unread counts or message ids change", () => {
  const first = JSON.stringify({ id: "req-1", server_time: 10, threads: [{ id: "m1", text: "hi", unread_count: 1 }] });
  const clock = JSON.stringify({ id: "req-2", server_time: 99, threads: [{ id: "m1", text: "hi", unread_count: 1 }] });
  assert.equal(responseDigest(first, "application/json").digest, responseDigest(clock, "application/json").digest);
  const more = JSON.stringify({ server_time: 100, threads: [{ id: "m2", text: "yo", unread_count: 2 }] });
  const dig = responseDigest(more, "application/json");
  assert.notEqual(dig.digest, responseDigest(first, "application/json").digest);
  assert.equal(dig.preview, "2 unread");
  const rootA = JSON.stringify({ id: "req-a", ok: true });
  const rootB = JSON.stringify({ id: "req-b", ok: true });
  const nestedA = JSON.stringify({ data: { id: "req-c" }, ok: true });
  const nestedB = JSON.stringify({ data: { id: "req-d" }, ok: true });
  assert.equal(responseDigest(rootA, "application/json").digest, responseDigest(rootB, "application/json").digest);
  assert.equal(responseDigest(nestedA, "application/json").digest, responseDigest(nestedB, "application/json").digest);
  const cursor = JSON.stringify({ last_message_id: "m9", ok: true });
  assert.notEqual(responseDigest(cursor, "application/json").digest, responseDigest(rootA, "application/json").digest);
});

test("replay baselines once, notifies on a real change, and treats 401 as needing a reopen", () => {
  const body = JSON.stringify({ threads: [{ id: "m1", unread_count: 1, text: "hi" }] });
  const base = interpretReplay(200, body, "application/json");
  assert.equal(base.action, "baseline");
  const same = interpretReplay(200, body, "application/json", base.digest);
  assert.equal(same.action, "same");
  const next = interpretReplay(200, JSON.stringify({ threads: [{ id: "m2", unread_count: 2, text: "yo" }] }), "application/json", base.digest);
  assert.equal(next.action, "notify");
  assert.equal(next.preview, "2 unread");
  assert.equal(interpretReplay(401, "", "").action, "reopen");
  assert.equal(interpretReplay(403, "{\"error\":\"no\"}", "application/json").action, "reopen");
  assert.equal(interpretReplay(429, "", "").action, "throttle");
  assert.equal(interpretReplay(500, "", "").action, "skip");
  assert.equal(interpretReplay(200, "{\"status\":\"fail\",\"message\":\"login_required\"}", "application/json").action, "reopen");
});

test("check state is waiting, active, needs a reopen, or unsupported for a live socket", () => {
  const now = 1_000_000;
  assert.equal(checkState({ method: "cloud" }, false, now), "waiting");
  assert.equal(checkState({ method: "cloud", recipe: { url: "https://api.example.com/inbox" } }, false, now), "active");
  assert.equal(checkState({ method: "cloud", networkStyle: "websocket" }, false, now), "unsupported");
  assert.equal(checkState({ method: "cloud", expired: true, recipe: { url: "https://api.example.com/inbox" } }, false, now), "reopen");
  assert.equal(checkState({ method: "cloud", sessionid: "s" }, true, now), "active");
  assert.equal(checkState({ method: "cloud" }, true, now), "waiting");
  assert.match(describeCheck("unsupported", false), /Messenger, WhatsApp, Discord/);
  assert.match(describeCheck("reopen", false), /Open the app once/);
  assert.match(describeCheck("waiting", true), /Instagram/);
});

test("a new recipe clears an expired session, and the same recipe keeps the baseline", () => {
  const app = { method: "cloud", updatedAt: 0, expired: true, expiredNotified: true, digest: "old", recipeKey: "stale" };
  const first = applyCapture(app, { name: "Chat", recipe: { url: "https://api.example.com/v1/inbox", method: "GET", headers: { Authorization: "Bearer a" } } }, 50);
  assert.equal(first.ok, true);
  assert.equal(app.expired, false);
  assert.equal(app.digest, undefined);
  assert.equal(app.name, "Chat");
  assert.equal(app.networkStyle, "http");
  app.digest = "kept";
  const same = applyCapture(app, { recipe: { url: "https://api.example.com/v1/inbox", method: "GET", headers: { Authorization: "Bearer a" } } }, 60);
  assert.equal(same.ok, true);
  assert.equal(app.digest, "kept");
  applyCapture(app, { networkStyle: "websocket" }, 70);
  assert.equal(app.networkStyle, "http");
  assert.ok(app.recipe);
  const socket = { method: "cloud", updatedAt: 0 };
  const noted = applyCapture(socket, { networkStyle: "websocket" }, 80);
  assert.equal(noted.kind, "socket");
  assert.equal(socket.networkStyle, "websocket");
  assert.equal(socket.recipe, undefined);
  const rejected = applyCapture({ method: "cloud", updatedAt: 0 }, { recipe: { url: "https://10.0.0.5/inbox", method: "GET", headers: { Cookie: "a=b" } } }, 90);
  assert.equal(rejected.ok, false);
});

test("a signed device token works without being stored, and reset revokes it", () => {
  const c = { topic: "assign-test", devices: {} as Record<string, { pairedAt: number }>, apps: {}, seen: {} };
  const token = newDeviceToken();
  assert.equal(isDevice(c, token), true);
  assert.equal(isDevice(c, "not-a-token"), false);
  assert.equal(isDevice(c, ""), false);
  c.devices.legacy = { pairedAt: 1 };
  assert.equal(isDevice(c, "legacy"), true);
  c.tokensRevokedAt = Date.now() + 60_000;
  assert.equal(isDevice(c, token), false);
  assert.equal(isDevice(c, "legacy"), true);
});
