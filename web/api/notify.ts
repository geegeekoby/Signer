// Owner Notifications control + device/dylib/cron endpoints, all in one function (Hobby 12-function limit).
// Dispatch by ?op=  :  (none)=owner, pair/register/ingest=device, poll=cron. Nothing secret is logged or returned.
import { json, isOwner } from "./_lib/http.js";
import {
  loadCfg, loadOrCreateCfg, saveCfg, ntfyUrl, ntfyDeepLink, pushNtfy, pollInstagram, isCloudSupported, canonMethod,
  freshCloudEvents, ingestKind,
  newPairCode, normaliseCode, savePairCode, takePairCode, newDeviceToken, isDevice,
} from "./_lib/notify.js";
import { errMsg } from "./_lib/http.js";
import type { AppRecord, CloudEvent, NotifyConfig, NotifyMethod } from "./_lib/notify.js";
import { applyCapture, checkState, describeCheck, replayRecipe } from "./_lib/recipe.js";
import { appIconUrl } from "./_lib/appicon.js";

function op(req: Request): string { return new URL(req.url).searchParams.get("op") || ""; }
function bearer(req: Request): string { return (req.headers.get("authorization") || "").replace(/^Bearer /, ""); }

function viewOf(a: AppRecord) {
  const instagram = isCloudSupported(a.bundleId);
  const state = checkState(a, instagram);
  const backoffMs = a.backoffUntil ? a.backoffUntil - Date.now() : 0;
  return {
    bundleId: a.bundleId, name: a.name || a.bundleId, method: canonMethod(a.method),
    cloudSupported: instagram, hasSession: !!(a.sessionid || a.bearer), hasRecipe: !!a.recipe,
    networkStyle: a.networkStyle || (a.recipe ? "http" : "unknown"),
    expired: state === "reopen", paused: backoffMs > 86400e3, resting: state === "resting",
    checkState: state, detail: describeCheck(state, instagram), sessionAt: a.sessionAt || null,
  };
}

export async function GET(req: Request) {
  if (op(req) === "poll") return poll(req);
  if (op(req) === "status") return deviceStatus(req);
  if (op(req) === "open") { // plain link from the page: works even if the page script didn't run
    if (!isOwner(req)) return Response.redirect(new URL(req.url).origin + "/", 302);
    const c = await loadOrCreateCfg();
    return new Response(null, { status: 302, headers: { Location: ntfyUrl(c.topic), "Cache-Control": "no-store" } });
  }
  // Owner: list apps + ntfy info. Never return tokens/sessions.
  if (!isOwner(req)) return json({ error: "forbidden" }, 403);
  let c; try { c = await loadOrCreateCfg(); } catch (e) { return json({ error: "Couldn't read notification settings (" + errMsg(e) + "). Reload in a moment." }, 503); }
  return json({
    topic: c.topic, ntfyUrl: ntfyUrl(c.topic), ntfyDeepLink: ntfyDeepLink(c.topic),
    devices: Object.keys(c.devices).length,
    apps: Object.values(c.apps).sort((a, b) => b.updatedAt - a.updatedAt).map(viewOf),
  });
}

// Paired phone: the same public status, with no recipe, cookie, or session.
async function deviceStatus(req: Request) {
  const c = await loadCfg();
  if (!isDevice(c, bearer(req))) return json({ error: "forbidden" }, 403);
  return json({ apps: Object.values(c.apps).map(viewOf) });
}

async function testForm(req: Request) {
  // "Send test notification" submitted as a plain HTML form (no JavaScript needed).
  if (!isOwner(req)) return Response.redirect(new URL(req.url).origin + "/", 303);
  const c = await loadCfg();
  const ok = await pushNtfy(c.topic, { title: "Assign", body: "Test notification from Assign. Notifications are working.", tags: "white_check_mark", icon: await appIconUrl(null, new URL(req.url).origin) });
  return new Response(null, { status: 303, headers: { Location: new URL(req.url).origin + "/?ntfytest=" + (ok ? "ok" : "fail") + "#notif", "Cache-Control": "no-store" } });
}

export async function POST(req: Request) {
  switch (op(req)) {
    case "testform": return testForm(req);
    case "pair": return pair(req);
    case "register": return register(req);
    case "test": return deviceTest(req);
    case "ingest": return ingest(req);
    case "recipe": return capture(req);
    case "poll": return poll(req);
    default: return ownerAction(req);
  }
}

// --- Owner (passcode cookie) ---
async function ownerAction(req: Request) {
  if (!isOwner(req)) return json({ error: "forbidden" }, 403);
  const body = (await req.json().catch(() => ({}))) as { action?: string; bundleId?: string; method?: NotifyMethod; sessionid?: string; dsUserId?: string };
  if (body.action === "pair") {
    // Stored on its own (see savePairCode), not inside the shared config.
    const code = newPairCode();
    await savePairCode(code, Date.now() + 10 * 60 * 1000);
    return json({ code, expiresInSec: 600 });
  }
  const c = await loadCfg();
  switch (body.action) {
    // How an app notifies is fixed when it's signed (Local / Cloud / Normal cards on Assign's Sign screen),
    // so there's no method switch here any more. Cloud alerts can be paused and resumed.
    case "pause": case "resume": {
      const a = body.bundleId && c.apps[body.bundleId];
      if (!a) return json({ error: "unknown app" }, 404);
      a.backoffUntil = body.action === "pause" ? Date.now() + 3650 * 86400e3 : undefined;
      a.backoffNotified = body.action === "pause"; a.updatedAt = Date.now(); await saveCfg(c);
      return json({ ok: true });
    }
    case "test": {
      const ok = await pushNtfy(c.topic, { title: "Assign", body: "Test notification from Assign. Notifications are working.", tags: "white_check_mark", icon: await appIconUrl(null, new URL(req.url).origin) });
      return json({ ok });
    }
    case "paste": { // hidden testing fallback (no page): seed a cloud app's session by hand
      const bundleId = body.bundleId || "com.burbn.instagram";
      if (!isCloudSupported(bundleId)) return json({ error: "unsupported app" }, 400);
      if (!body.sessionid) return json({ error: "sessionid required" }, 400);
      const a = c.apps[bundleId] || { bundleId, method: "cloud" as NotifyMethod, updatedAt: 0 };
      a.sessionid = body.sessionid; a.dsUserId = body.dsUserId; a.sessionAt = Date.now();
      a.expired = false; a.expiredNotified = false; a.method = "cloud"; a.updatedAt = Date.now();
      c.apps[bundleId] = a; delete c.seen[bundleId]; await saveCfg(c);
      return json({ ok: true, bundleId });
    }
    case "remove": {
      if (body.bundleId) { delete c.apps[body.bundleId]; delete c.seen[body.bundleId]; await saveCfg(c); }
      return json({ ok: true });
    }
    case "reset": { c.apps = {}; c.devices = {}; c.seen = {}; delete c.pair; c.tokensRevokedAt = Date.now(); await saveCfg(c); return json({ ok: true }); }
    default: return json({ error: "unknown action" }, 400);
  }
}

// --- Assign app exchanges an owner-shown pairing code for a device token ---
async function pair(req: Request) {
  const body = (await req.json().catch(() => ({}))) as { code?: string };
  const code = normaliseCode(body.code);
  // Read (and, the first time, save) the topic BEFORE using up the code. A failed read used to
  // burn a valid code and then tell the phone to try again with that same code.
  let c; try { c = await loadOrCreateCfg(); } catch (e) { return json({ error: "Assign Web couldn't read its settings (" + errMsg(e) + "). Try again." }, 503); }
  if (!(await takePairCode(code))) {
    await new Promise(r => setTimeout(r, 800));
    return json({ error: "That code isn't valid or has expired. Show a new code in Assign Web and enter it within 10 minutes." }, 401);
  }
  const token = newDeviceToken(); // signed: nothing to store, so a concurrent save can't lose it
  return json({ token, ntfyTopic: c.topic, ntfyUrl: ntfyUrl(c.topic), ntfyDeepLink: ntfyDeepLink(c.topic), ingestUrl: new URL("/api/notify?op=ingest", req.url).toString(), registerUrl: new URL("/api/notify?op=register", req.url).toString() });
}

// --- Paired Assign app asks the server to send a test push to its ntfy topic (device-token auth) ---
async function deviceTest(req: Request) {
  const c = await loadCfg();
  if (!isDevice(c, bearer(req))) return json({ error: "This iPhone isn't paired with Assign Web any more. Pair it again." }, 403);
  const ok = await pushNtfy(c.topic, { title: "Assign", body: "Test notification from Assign. Notifications are working.", tags: "white_check_mark", icon: await appIconUrl(null, new URL(req.url).origin) });
  return json({ ok });
}

// --- Assign app registers an app it signed/installed (device-token auth) ---
async function register(req: Request) {
  const c = await loadCfg();
  if (!isDevice(c, bearer(req))) return json({ error: "forbidden" }, 403);
  const body = (await req.json().catch(() => ({}))) as { bundleId?: string; name?: string; method?: NotifyMethod; click?: string };
  if (!body.bundleId) return json({ error: "bundleId required" }, 400);
  const method: NotifyMethod = canonMethod(body.method);
  const a = c.apps[body.bundleId] || { bundleId: body.bundleId, method, updatedAt: 0 };
  a.name = body.name || a.name;
  if (body.method) a.method = method;
  if (typeof body.click === "string" && body.click) a.click = body.click;
  a.updatedAt = Date.now(); c.apps[body.bundleId] = a; await saveCfg(c);
  return json({ ok: true });
}

// --- Injected dylib uploads a captured session for a Cloud app (device-token auth) ---
async function ingest(req: Request) {
  const c = await loadCfg();
  if (!isDevice(c, bearer(req))) return json({ error: "forbidden" }, 403);
  const body = (await req.json().catch(() => ({}))) as { bundleId?: string; sessionid?: string; dsUserId?: string; bearer?: string; events?: CloudEvent[] };
  const bundleId = body.bundleId || "";
  const kind = ingestKind(bundleId, body);
  if (kind === "events") {
    const { fresh, delivered } = freshCloudEvents(c.apps[bundleId]?.deliveredIds, (body.events || []).slice(0, 20));
    const a = c.apps[bundleId] || { bundleId, method: "cloud" as NotifyMethod, updatedAt: 0 };
    a.deliveredIds = delivered;
    if (a.method === "off" || a.method === "normal") a.method = "cloud";
    a.updatedAt = Date.now();
    c.apps[bundleId] = a;
    const paused = !!(a.backoffUntil && a.backoffUntil - Date.now() > 86400e3);
    let pushed = 0;
    if (a.method === "cloud" && !paused) {
      const origin = new URL(req.url).origin;
      const title = (a.name || bundleId).slice(0, 80);
      const icon = await appIconUrl(bundleId, origin);
      for (const e of fresh) {
        const text = [e.title, e.body].filter(Boolean).join("\n").slice(0, 180);
        if (!text) continue;
        const ok = await pushNtfy(c.topic, { title, body: text, click: a.click, tags: "bell", icon });
        if (ok) pushed++;
      }
    }
    await saveCfg(c);
    return json({ ok: true, pushed });
  }
  if (kind !== "session") {
    // Same replies as before event ingest existed: an app the poller can't check is "unsupported",
    // and a supported app with no session is "no auth".
    if (!bundleId || !isCloudSupported(bundleId)) return json({ error: "unsupported app" }, 400);
    return json({ error: "no auth" }, 400);
  }
  const a = c.apps[bundleId] || { bundleId, method: "cloud" as NotifyMethod, updatedAt: 0 };
  a.sessionid = body.sessionid; a.dsUserId = body.dsUserId; a.bearer = body.bearer; a.sessionAt = Date.now();
  a.expired = false; a.expiredNotified = false;
  if (a.method === "off" || a.method === "normal") a.method = "cloud";
  a.updatedAt = Date.now(); c.apps[bundleId] = a; delete c.seen[bundleId]; await saveCfg(c);
  return json({ ok: true });
}

// --- Injected dylib uploads a check recipe, or reports that the app only uses a live socket ---
async function capture(req: Request) {
  const c = await loadCfg();
  if (!isDevice(c, bearer(req))) return json({ error: "forbidden" }, 403);
  const body = (await req.json().catch(() => ({}))) as { bundleId?: string };
  const bundleId = body.bundleId || "";
  if (!bundleId || bundleId.length > 200) return json({ error: "bundleId required" }, 400);
  const a = c.apps[bundleId] || { bundleId, method: "cloud" as NotifyMethod, updatedAt: 0 };
  const saved = applyCapture(a, body, Date.now());
  if (!saved.ok) return json({ error: saved.error }, 400);
  c.apps[bundleId] = a;
  await saveCfg(c);
  return json({ ok: true, checkState: checkState(a, isCloudSupported(bundleId)) });
}

// Non-Instagram Cloud apps: replay the captured read, or say the app is socket-only.
async function pollGeneric(c: NotifyConfig, a: AppRecord, origin: string): Promise<{ pushed: number; checked: boolean; changed: boolean }> {
  let pushed = 0, changed = false, checked = false;
  const name = a.name || "This app";
  if (a.backoffUntil && Date.now() < a.backoffUntil) return { pushed, checked, changed };
  if (a.networkStyle === "websocket" && !a.recipe) {
    if (!a.unsupportedNotified) {
      await pushNtfy(c.topic, { title: "Assign", body: name + " only stays connected with a live socket, so Assign can't check it while it's closed. Open the app to see new messages.", tags: "warning", icon: await appIconUrl(a.bundleId, origin) });
      a.unsupportedNotified = true;
      changed = true;
    }
    return { pushed, checked, changed };
  }
  if (!a.recipe || a.expired) return { pushed, checked, changed };
  checked = true;
  const decision = await replayRecipe(a.recipe, a.digest);
  if (decision.action === "skip") return { pushed, checked, changed };
  if (decision.action === "throttle") {
    a.backoffUntil = Date.now() + 5 * 60 * 1000;
    if (!a.backoffNotified) {
      await pushNtfy(c.topic, { title: "Assign", body: name + " is rate-limiting. Pausing its notifications for a few minutes.", tags: "hourglass", icon: await appIconUrl(null, origin) });
      a.backoffNotified = true;
    }
    return { pushed, checked, changed: true };
  }
  if (decision.action === "reopen") {
    a.expired = true;
    if (!a.expiredNotified) {
      await pushNtfy(c.topic, { title: "Assign", body: name + " sign-in expired. Open it once so Assign can capture a fresh session.", tags: "warning", priority: "high", icon: await appIconUrl(a.bundleId, origin) });
      a.expiredNotified = true;
    }
    return { pushed, checked, changed: true };
  }
  if (a.expired || a.backoffUntil) { a.expired = false; a.expiredNotified = false; a.backoffUntil = undefined; a.backoffNotified = false; changed = true; }
  if (decision.action === "baseline" || decision.action === "same") {
    if (a.digest !== decision.digest) { a.digest = decision.digest; changed = true; }
    return { pushed, checked, changed };
  }
  const ok = await pushNtfy(c.topic, { title: (a.name || "Assign").slice(0, 80), body: decision.preview, click: a.click, tags: "bell", icon: await appIconUrl(a.bundleId, origin) });
  if (ok) pushed++;
  a.digest = decision.digest;
  return { pushed, checked, changed: true };
}

// --- Scheduled poll (CRON_SECRET) ---
async function poll(req: Request) {
  const b = bearer(req);
  const okAuth = (!!process.env.CRON_SECRET && b === process.env.CRON_SECRET) || (!!process.env.SIGNER_RUNNER_SECRET && b === process.env.SIGNER_RUNNER_SECRET);
  if (!okAuth) return json({ error: "forbidden" }, 403);
  const c = await loadCfg();
  let pushed = 0, checked = 0, changed = false;
  const origin = new URL(req.url).origin;
  for (const a of Object.values(c.apps)) {
    if (a.method !== "cloud") continue;
    if (!isCloudSupported(a.bundleId)) {
      const g = await pollGeneric(c, a, origin);
      pushed += g.pushed;
      if (g.checked) checked++;
      if (g.changed) changed = true;
      continue;
    }
    if (!a.sessionid && !a.bearer) continue;
    if (a.backoffUntil && Date.now() < a.backoffUntil) continue; // throttled/challenge: resting
    checked++;
    const lastTs = c.seen[a.bundleId] ?? 0;
    const res = await pollInstagram(a, lastTs);
    if (!res.ok) {
      if (res.reason === "throttled") {
        a.backoffUntil = Date.now() + 5 * 60 * 1000; // rest this account for ~5 minutes
        if (!a.backoffNotified) {
          await pushNtfy(c.topic, { title: "Assign", body: "Instagram is rate-limiting or asking for a security check. Pausing its notifications for a few minutes.", tags: "hourglass", icon: await appIconUrl(null, new URL(req.url).origin) });
          a.backoffNotified = true;
        }
        changed = true;
        continue;
      }
      // reason === "expired"
      if (!a.expiredNotified) {
        await pushNtfy(c.topic, { title: "Assign", body: "Instagram sign-in expired. Open Instagram (signed by Assign) to reconnect notifications.", tags: "warning", priority: "high", icon: await appIconUrl(null, new URL(req.url).origin) });
        a.expired = true; a.expiredNotified = true; changed = true;
      }
      continue;
    }
    if (res.ok) {
      if (a.expired || a.backoffUntil) { a.expired = false; a.expiredNotified = false; a.backoffUntil = undefined; a.backoffNotified = false; changed = true; }
      if (lastTs === 0) { c.seen[a.bundleId] = res.maxTs; changed = true; }
      else {
        for (const e of res.events) {
          const ok = await pushNtfy(c.topic, { title: "Instagram", body: e.sender + ": " + e.preview, click: a.click || "instagram://direct-inbox", tags: "speech_balloon", icon: await appIconUrl(a.bundleId, new URL(req.url).origin) });
          if (ok) pushed++;
        }
        if (res.maxTs > lastTs) { c.seen[a.bundleId] = res.maxTs; changed = true; }
      }
    }
  }
  if (changed) {
    // Merge into a fresh read so a save here doesn't undo anything the owner or app changed meanwhile.
    // A 404 comes back as a brand-new empty topic; saving that would wipe the list, so keep this copy.
    let fresh = c;
    try {
      const next = await loadCfg();
      const wiped = next.topic !== c.topic && Object.keys(next.apps).length === 0 && Object.keys(c.apps).length > 0;
      if (!wiped) fresh = next;
    } catch { /* keep c */ }
    if (fresh !== c) {
      for (const [id, a] of Object.entries(c.apps)) {
        const f = fresh.apps[id]; if (!f) continue;
        // A recipe captured while this poll was in flight wins over a replay of the old one.
        const sameRecipe = f.recipeKey === a.recipeKey;
        if (sameRecipe || isCloudSupported(id)) {
          f.expired = a.expired; f.expiredNotified = a.expiredNotified; f.backoffNotified = a.backoffNotified;
          if (!(f.backoffUntil && f.backoffUntil - Date.now() > 86400e3)) f.backoffUntil = a.backoffUntil; // keep an owner pause
          if (sameRecipe) f.digest = a.digest;
        }
        if (a.unsupportedNotified) f.unsupportedNotified = true;
        if (a.deliveredIds?.length) {
          const merged = new Set([...(f.deliveredIds || []), ...a.deliveredIds]);
          f.deliveredIds = [...merged].slice(-200);
        }
      }
      for (const [id, ts] of Object.entries(c.seen)) {
        // A missing key was deleted on purpose (a new Instagram session re-baselines). Don't put it back.
        if (fresh.seen[id] == null) continue;
        fresh.seen[id] = Math.max(fresh.seen[id], ts);
      }
    }
    await saveCfg(fresh);
  }
  return json({ checked, pushed });
}
