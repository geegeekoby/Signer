// Assign Web page script. Bundled by scripts/build.mjs into public/app.js (target Safari/iOS 16.4+).
import { upload } from "@vercel/blob/client";
const $ = (id) => document.getElementById(id);
const api = async (path, opts = {}) => { const r = await fetch(path, { credentials: "same-origin", headers: { "content-type": "application/json", "x-assign-sid": SID }, ...opts }); const j = await r.json().catch(() => ({})); if (!r.ok && !j.needs2fa) throw new Error(j.error || ("HTTP " + r.status)); return j; };
// --- fresh start on every load/refresh: clear anything the browser kept, and use a random page-load id.
// Only the return from the device-ID profile (/?udid=registered&sid=...) keeps the id, so the device just registered is the one used.
try { localStorage.clear(); } catch {}
try { sessionStorage.clear(); } catch {}
const _q = new URLSearchParams(location.search);
const _ret = _q.get("udid") === "registered" && /^[0-9a-f]{32}$/.test(_q.get("sid") || "") ? _q.get("sid") : null;
const SID = _ret || [...crypto.getRandomValues(new Uint8Array(16))].map((b) => b.toString(16).padStart(2, "0")).join("");
if (_q.get("udid")) history.replaceState(null, "", "/");
window.addEventListener("pageshow", (e) => { if (e.persisted) location.reload(); }); // back/forward cache would otherwise restore an old page
let S = {}, meta = null, pending2fa = false;

async function refresh() {
  S = await api("/api/session");
  $("gate").classList.toggle("hide", S.owner); $("app").classList.toggle("hide", !S.owner); $("out").classList.toggle("hide", !S.owner);
  if (!S.owner) return;
  if (!$("udidlink").dataset.t) api("/api/udid?token=1").then((x) => { $("udidlink").href = "/api/udid?t=" + encodeURIComponent(x.token); $("udidlink").dataset.t = "1"; }).catch(() => {});
  $("dev").textContent = S.device ? "Registered: " + (S.device.product || "iPhone") + ", UDID ending " + String(S.device.udid).slice(-6) + " (UDID " + S.device.udid + ")" : "Not registered yet. Every reload starts fresh: tap the button below to register this iPhone.";
  $("s1").classList.toggle("done", !!S.device);
  $("ai").textContent = S.apple ? "Signed in as " + S.apple.appleID + " · " + S.apple.team + (S.apple.free ? " (free account: 7-day apps)" : "") : "";
  $("s2").classList.toggle("done", !!S.apple); $("af").classList.toggle("hide", !!S.apple); $("lo").classList.toggle("hide", !S.apple);
  if (!S.dispatchConfigured) $("st").textContent = "Signing isn't set up yet: the GITHUB_DISPATCH_TOKEN environment variable is missing from the Production environment of the signer-web project in Vercel. Add it there, then redeploy.";
  $("sb").disabled = !(S.device && S.apple && meta);
  loadNotif();
}
$("pcb").onclick = async () => { $("pce").textContent = ""; try { await api("/api/session", { method: "POST", body: JSON.stringify({ passcode: $("pc").value }) }); $("pc").value = ""; if (new URLSearchParams(location.search).get("udid")) { history.replaceState(null, "", "/"); }
    await refresh();
  } catch (e) { $("pce").textContent = e.message; } };

// --- Notifications (apps registered from Assign installs) ---
async function loadNotif() {
  let d; try { d = await api('/api/notify'); } catch (e) { if ($('notifErr')) $('notifErr').textContent = "Couldn't load notifications: " + e.message; return; }
  const sub = $('notifSub');
  if (sub) sub.href = d.ntfyUrl;
  if ($('notifTopic')) $('notifTopic').textContent = d.topic;
  const L = $('notifList'); L.innerHTML = '';
  if (!d.apps || !d.apps.length) { L.innerHTML = '<div class="mut">No apps yet. Connect the Assign app above, then sign an app with Local or Cloud in Assign and it shows up here.</div>'; return; }
  const label = { cloud: 'Cloud', local: 'Local', normal: 'Normal' };
  for (const a of d.apps) {
    const m = label[a.method] ? a.method : 'normal';
    const row = document.createElement('div'); row.className = 'app';
    let state = '', warn = false;
    if (m === 'cloud') {
      if (!a.cloudSupported) { state = 'Alerts this app posts are sent through ntfy. Assign Web can only check an account while the app is closed for Instagram.'; }
      else if (a.paused) state = 'Paused.';
      else if (a.resting) { state = 'Instagram is rate-limiting. Checking pauses for a few minutes.'; warn = true; }
      else if (a.expired) { state = 'Instagram sign-in expired. Open Instagram (signed by Assign) once to reconnect.'; warn = true; }
      else if (!a.hasSession) { state = 'Waiting: open Instagram (signed by Assign) once so Assign Web can start checking.'; warn = true; }
      else state = 'Checked about once a minute. Alerts arrive through ntfy.';
    } else if (m === 'local') state = 'On-device notifications from Assign.';
    else state = 'No Assign notifications. The app uses its own.';
    row.innerHTML = '<div class="nm"><b>' + escapeHtml(a.name) + '</b><div class="bid">' + escapeHtml(a.bundleId) + '</div><span class="badge ' + m + '">' + label[m] + '</span><div class="state' + (warn ? ' warn' : '') + '">' + escapeHtml(state) + '</div></div>';
    const acts = document.createElement('div'); acts.className = 'acts';
    const act = function (text, body, cls) { const b = document.createElement('button'); b.textContent = text; b.className = 'small ' + (cls || 'sec');
      b.onclick = async function () { $('notifErr').textContent = ''; b.disabled = true; try { await api('/api/notify', { method: 'POST', body: JSON.stringify(body) }); loadNotif(); } catch (e) { $('notifErr').textContent = e.message; b.disabled = false; } }; acts.append(b); };
    if (m === 'cloud' && a.cloudSupported) act(a.paused ? 'Resume' : 'Pause', { action: a.paused ? 'resume' : 'pause', bundleId: a.bundleId });
    act('Remove', { action: 'remove', bundleId: a.bundleId });
    row.append(acts); L.append(row);
  }
}
function escapeHtml(s){ return String(s).replace(/[&<>"']/g, function(c){ return ({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'})[c]; }); }
(function(){ const t = new URLSearchParams(location.search).get('ntfytest'); if (t && $('notifTe')) { $('notifTe').textContent = t === 'ok' ? 'Sent. Check ntfy on your iPhone.' : 'ntfy did not accept it. Try again.'; if ($('notifNtfy')) $('notifNtfy').scrollIntoView(); } })();
if ($('notifCopy')) $('notifCopy').onclick = async function(){ const t = $('notifTopic').textContent; try { await navigator.clipboard.writeText(t); } catch(e){ const r=document.createRange(); r.selectNodeContents($('notifTopic')); const sl=getSelection(); sl.removeAllRanges(); sl.addRange(r); try{document.execCommand('copy');}catch(_){} } $('notifCopy').textContent='Copied'; setTimeout(function(){ $('notifCopy').textContent='Copy topic'; },1500); };
if ($('notifTest')) $('notifTest').onclick = async function(ev){ ev.preventDefault(); $('notifTe').textContent='Sending\u2026'; try { const r = await api('/api/notify',{method:'POST',body:JSON.stringify({action:'test'})}); $('notifTe').textContent = r.ok ? 'Sent. Check ntfy on your iPhone.' : 'ntfy did not accept it. Try again.'; } catch(e){ $('notifTe').textContent = e.message; } };
let pairTimer = 0;
if ($('notifPairBtn')) $('notifPairBtn').onclick = async function(){
  const btn = $('notifPairBtn'), out = $('notifPairCode'), exp = $('notifPairExp'); exp.textContent = ''; btn.disabled = true;
  try {
    const r = await api('/api/notify',{method:'POST',body:JSON.stringify({action:'pair'})});
    out.textContent = r.code.slice(0, 4) + ' ' + r.code.slice(4); out.classList.remove('hide'); btn.textContent = 'Show a new code';
    const end = Date.now() + (r.expiresInSec || 600) * 1000; clearInterval(pairTimer);
    const tick = function(){ const s = Math.max(0, Math.round((end - Date.now()) / 1000));
      if (!s) { clearInterval(pairTimer); out.classList.add('hide'); exp.textContent = 'That code expired. Show a new one.'; return; }
      exp.textContent = 'Works once, for ' + Math.floor(s / 60) + ':' + String(s % 60).padStart(2, '0') + ' more. Spaces don\'t matter.'; };
    tick(); pairTimer = setInterval(tick, 1000);
  } catch(e){ exp.textContent = "Couldn't make a code: " + e.message; } finally { btn.disabled = false; }
};

refresh().catch((e) => { $("gate").classList.remove("hide"); $("pce").textContent = "Couldn't reach the server: " + e.message; });
$("out").onclick = async () => { await api("/api/session", { method: "DELETE" }); location.reload(); };
$("lo").onclick = async () => { await api("/api/apple", { method: "POST", body: JSON.stringify({ action: "logout" }) }); refresh(); };
$("ab").onclick = async () => {
  $("ae").textContent = ""; $("ab").disabled = true;
  try {
    const body = { appleId: $("aid").value, password: $("apw").value };
    if (pending2fa) body.code = $("code").value;
    const j = await api("/api/apple", { method: "POST", body: JSON.stringify(body) });
    if (j.needs2fa) {
      pending2fa = true; $("tf").classList.remove("hide"); $("ab").textContent = "Verify code";
      $("tfm").textContent = j.method === "sms" ? "Enter the code Apple texted you." : "Enter the code shown on your trusted Apple device.";
      $("phones").innerHTML = ""; for (const p of j.phones || []) { const b = document.createElement("button"); b.className = "sec"; b.textContent = "Text code to " + p.numberWithDialCode;
        b.onclick = async () => { try { await api("/api/apple", { method: "POST", body: JSON.stringify({ action: "sms", phoneId: p.id }) }); $("tfm").textContent = "Enter the code Apple texted you."; } catch (e) { $("ae").textContent = e.message; } }; $("phones").append(b); }
    } else { pending2fa = false; $("apw").value = ""; $("code").value = ""; $("tf").classList.add("hide"); $("ab").textContent = "Sign in"; refresh(); }
  } catch (e) { $("ae").textContent = e.message; } finally { $("ab").disabled = false; }
};

// --- Read Payload/*.app/Info.plist from the IPA locally (zip central directory + inflate + XML/binary plist).
async function readInfo(file) {
  const tail = new DataView(await file.slice(Math.max(0, file.size - 65557)).arrayBuffer());
  let eocd = -1; for (let i = tail.byteLength - 22; i >= 0; i--) if (tail.getUint32(i, true) === 0x06054b50) { eocd = i; break; }
  if (eocd < 0) throw new Error("Not a zip/IPA");
  let cdSize = tail.getUint32(eocd + 12, true), cdOff = tail.getUint32(eocd + 16, true);
  if (cdOff === 0xffffffff) { // zip64
    const loc = eocd - 20; const z64 = Number(tail.getBigUint64(loc + 8, true));
    const r = new DataView(await file.slice(z64, z64 + 56).arrayBuffer()); cdSize = Number(r.getBigUint64(40, true)); cdOff = Number(r.getBigUint64(48, true));
  }
  const cd = new DataView(await file.slice(cdOff, cdOff + cdSize).arrayBuffer()); const dec = new TextDecoder();
  for (let p = 0; p < cd.byteLength && cd.getUint32(p, true) === 0x02014b50;) {
    const method = cd.getUint16(p + 10, true), csize = cd.getUint32(p + 20, true), nl = cd.getUint16(p + 28, true), xl = cd.getUint16(p + 30, true), cl = cd.getUint16(p + 32, true);
    let off = cd.getUint32(p + 42, true); const name = dec.decode(new Uint8Array(cd.buffer, p + 46, nl));
    if (/^Payload\/[^/]+\.app\/Info\.plist$/.test(name)) {
      const lh = new DataView(await file.slice(off, off + 30).arrayBuffer()); const start = off + 30 + lh.getUint16(26, true) + lh.getUint16(28, true);
      let data = await file.slice(start, start + csize).arrayBuffer();
      if (method === 8) data = await new Response(new Blob([data]).stream().pipeThrough(new DecompressionStream("deflate-raw"))).arrayBuffer();
      return parsePlist(new Uint8Array(data));
    }
    p += 46 + nl + xl + cl;
  }
  throw new Error("No app Info.plist found in this IPA");
}
function parsePlist(u) {
  const head = new TextDecoder().decode(u.slice(0, 8));
  if (head !== "bplist00") { const doc = new DOMParser().parseFromString(new TextDecoder().decode(u), "text/xml"); const walk = (n) => { switch (n.tagName) {
    case "dict": { const o = {}; const c = [...n.children]; for (let i = 0; i < c.length; i += 2) o[c[i].textContent] = walk(c[i + 1]); return o; }
    case "array": return [...n.children].map(walk); case "integer": case "real": return Number(n.textContent); case "true": return true; case "false": return false; default: return n.textContent; } };
    return walk(doc.querySelector("plist > *")); }
  const dv = new DataView(u.buffer, u.byteOffset, u.byteLength); const t = u.length - 32;
  const os = u[t + 6], rs = u[t + 7], num = Number(dv.getBigUint64(t + 8)), top = Number(dv.getBigUint64(t + 16)), ot = Number(dv.getBigUint64(t + 24));
  const rd = (o, n) => { let v = 0; for (let i = 0; i < n; i++) v = v * 256 + u[o + i]; return v; };
  const off = (i) => rd(ot + i * os, os);
  const obj = (i) => { let o = off(i); const m = u[o], hi = m >> 4; let lo = m & 15, s = o + 1;
    const len = () => { if (lo !== 15) return lo; const b = u[s]; const n = 1 << (b & 15); const v = rd(s + 1, n); s += 1 + n; return v; };
    switch (hi) { case 0: return lo === 9; case 1: return rd(s, 1 << lo); case 5: { const n = len(); return new TextDecoder().decode(u.slice(s, s + n)); }
      case 6: { const n = len(); let r = ""; for (let k = 0; k < n; k++) r += String.fromCharCode(rd(s + 2 * k, 2)); return r; }
      case 10: { const n = len(); return Array.from({ length: n }, (_, k) => obj(rd(s + k * rs, rs))); }
      case 13: { const n = len(); const r = {}; for (let k = 0; k < n; k++) r[obj(rd(s + k * rs, rs))] = obj(rd(s + (n + k) * rs, rs)); return r; }
      default: return null; } };
  return obj(top);
}
$("ipa").onchange = async () => {
  meta = null; $("meta").textContent = ""; $("se").textContent = ""; const f = $("ipa").files[0]; if (!f) return refresh();
  try { const i = await readInfo(f); meta = { bundleId: i.CFBundleIdentifier, name: i.CFBundleDisplayName || i.CFBundleName || "App", version: i.CFBundleVersion || i.CFBundleShortVersionString || "1.0" };
    $("meta").textContent = meta.name + " · " + meta.bundleId + " · " + meta.version + " · " + (f.size / 1048576).toFixed(1) + " MB"; } catch (e) { $("se").textContent = e.message; }
  refresh();
};
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const isNet = (e) => e instanceof TypeError || /load failed|failed to fetch|network connection|networkerror/i.test(String(e && e.message));
const post = (body) => api("/api/sign", { method: "POST", body: JSON.stringify(body) });
$("sb").onclick = async () => {
  const f = $("ipa").files[0]; $("se").textContent = ""; $("dl").classList.add("hide"); $("hint").classList.add("hide"); $("sb").disabled = true; $("pr").classList.remove("hide");
  try {
    $("st").textContent = "Uploading…";
    const b = await upload("uploads/app.ipa", f, { access: "public", handleUploadUrl: "/api/upload", multipart: f.size > 50e6, onUploadProgress: (e) => $("pr").value = e.percentage });
    $("pr").classList.add("hide");
    let s, tries = 0;
    for (;;) { try { s = await post({ action: "start", ipaUrl: b.url, ...meta }); break; } catch (e) { if (isNet(e) && ++tries < 4) { await sleep(1500); continue; } throw e; } }
    const id = s.id; let netFails = 0, soft = 0;
    // Apple work runs as short steps; if the connection drops, ask where the job got to and carry on.
    while (s.status === "preparing") {
      $("st").textContent = "Step " + s.stepNumber + " of " + s.steps + ": " + s.label + "…";
      try {
        s = await post({ action: "step", id }); netFails = 0;
        if (s.busy) await sleep(2500);
        else if (s.retryable) { if (++soft > 3) throw new Error(s.error); $("st").textContent = "Apple was slow (" + s.error + "). Retrying…"; await sleep(2000); }
      } catch (e) {
        if (isNet(e) && ++netFails <= 8) { $("st").textContent = "Connection dropped. Checking where we got to…"; await sleep(2000); try { s = await api("/api/sign?id=" + id); } catch {} continue; }
        throw e;
      }
    }
    if (s.status === "failed") throw new Error(s.error + (s.failedStep ? " (while: " + s.failedStep + ")" : ""));
    $("st").textContent = "Signing on GitHub Actions (about 1–2 minutes)…";
    let gone = 0;
    for (let n = 0; n < 120; n++) {
      await sleep(4000);
      try { s = await api("/api/sign?id=" + id); gone = 0; } catch (e) { if (isNet(e) && ++gone < 8) continue; throw e; }
      if (s.status === "done") {
        $("st").textContent = "Signed as " + s.bundleId + (s.deviceLabel ? " for " + s.deviceLabel : "") + ".";
        if (s.downloadUrl) { $("dl").href = s.downloadUrl; $("dl").classList.remove("hide"); }
        $("hint").textContent = "Save it to Files, then open it in Assign (Library › Import) and install it from there. The file only works on the iPhone whose device-ID profile you installed above.";
        $("hint").classList.remove("hide"); return; }
      if (s.status === "failed") throw new Error((s.error || "Signing failed") + (s.runUrl ? " (run: " + s.runUrl + ")" : ""));
      $("st").textContent = s.status === "signing" ? "Signing…" : "Waiting for a GitHub runner…";
    }
    throw new Error("Timed out waiting for the signing job");
  } catch (e) { $("se").textContent = e.message; } finally { $("sb").disabled = false; $("pr").classList.add("hide"); }
};
refresh().catch((e) => { $("gate").classList.remove("hide"); $("pce").textContent = "Couldn't reach the server: " + e.message; });
