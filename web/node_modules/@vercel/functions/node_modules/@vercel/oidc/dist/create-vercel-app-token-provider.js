"use strict";
var __defProp = Object.defineProperty;
var __getOwnPropDesc = Object.getOwnPropertyDescriptor;
var __getOwnPropNames = Object.getOwnPropertyNames;
var __hasOwnProp = Object.prototype.hasOwnProperty;
var __export = (target, all) => {
  for (var name in all)
    __defProp(target, name, { get: all[name], enumerable: true });
};
var __copyProps = (to, from, except, desc) => {
  if (from && typeof from === "object" || typeof from === "function") {
    for (let key of __getOwnPropNames(from))
      if (!__hasOwnProp.call(to, key) && key !== except)
        __defProp(to, key, { get: () => from[key], enumerable: !(desc = __getOwnPropDesc(from, key)) || desc.enumerable });
  }
  return to;
};
var __toCommonJS = (mod) => __copyProps(__defProp({}, "__esModule", { value: true }), mod);
var create_vercel_app_token_provider_exports = {};
__export(create_vercel_app_token_provider_exports, {
  createVercelAppAuthHeaders: () => createVercelAppAuthHeaders,
  createVercelAppTokenProvider: () => createVercelAppTokenProvider
});
module.exports = __toCommonJS(create_vercel_app_token_provider_exports);
var import_auth_errors = require("./auth-errors");
var import_version = require("./version");
const TOKEN_ENDPOINT = "https://api.vercel.com/login/oauth/token";
const OIDC_BEARER_ASSERTION_TYPE = "urn:vercel:params:oauth:client-assertion-type:oidc-bearer";
const DEFAULT_EXPIRATION_BUFFER_MS = 6e4;
const REQUEST_TIMEOUT_MS = 3e4;
const RETRY_DELAY_MS = 5e3;
const MAX_RETRY_DELAY_MS = 3e4;
const MAX_RETRY_AFTER_MS = 3e5;
function createVercelAppTokenProvider(options) {
  const { clientId, teamId } = options;
  if (!clientId) {
    throw new TypeError("`clientId` is required.");
  }
  if (options.oidcToken === void 0 === (options.clientSecret === void 0)) {
    throw new TypeError("Pass exactly one of `oidcToken` or `clientSecret`.");
  }
  if (options.clientSecret !== void 0 && !options.clientSecret) {
    throw new TypeError("`clientSecret` must not be empty.");
  }
  if (options.oidcToken === "") {
    throw new TypeError("`oidcToken` must not be empty.");
  }
  const bufferMs = options.expirationBufferMs ?? DEFAULT_EXPIRATION_BUFFER_MS;
  if (!(bufferMs >= 0)) {
    throw new TypeError("`expirationBufferMs` must be 0 or more.");
  }
  let cached;
  let pending;
  let failure;
  let failures = 0;
  async function getNewToken() {
    try {
      const signal = AbortSignal.timeout(REQUEST_TIMEOUT_MS);
      const auth = options.clientSecret !== void 0 ? { clientSecret: options.clientSecret } : {
        oidcToken: await untilAborted(
          readOidcToken(options.oidcToken),
          signal
        )
      };
      const requestedAt = Date.now();
      const { accessToken, expiresIn } = await requestVercelAppToken({
        clientId,
        teamId: teamId || ("oidcToken" in auth ? getOwnerId(auth.oidcToken) : void 0),
        auth,
        signal
      });
      const lifetimeMs = expiresIn * 1e3;
      const expiresAt = requestedAt + lifetimeMs;
      const refreshMs = Math.min(bufferMs, lifetimeMs / 2);
      cached = {
        token: accessToken,
        expiresAt,
        refreshAt: expiresAt - refreshMs,
        waitAt: expiresAt - refreshMs / 2
      };
      failure = void 0;
      failures = 0;
      return accessToken;
    } catch (error) {
      failures += 1;
      failure = {
        error,
        retryAt: Date.now() + getRetryDelayMs(failures, error)
      };
      if (cached !== void 0 && Date.now() < cached.expiresAt) {
        return cached.token;
      }
      throw error;
    }
  }
  return () => {
    const now = Date.now();
    if (cached !== void 0 && now < cached.refreshAt) {
      return Promise.resolve(cached.token);
    }
    const validToken = cached !== void 0 && now < cached.expiresAt ? cached.token : void 0;
    if (pending === void 0 && failure !== void 0 && now < failure.retryAt) {
      return validToken !== void 0 ? Promise.resolve(validToken) : Promise.reject(failure.error);
    }
    if (pending === void 0) {
      pending = getNewToken().finally(() => {
        pending = void 0;
      });
      pending.catch(() => {
      });
    }
    if (cached === void 0 || now >= cached.expiresAt) {
      return pending;
    }
    if (now < cached.waitAt) {
      return Promise.resolve(cached.token);
    }
    return waitAtMost(pending, (cached.expiresAt - now) / 2, cached.token);
  };
}
function createVercelAppAuthHeaders(options) {
  const getVercelAppToken = createVercelAppTokenProvider(options);
  return async () => ({
    authorization: `Bearer ${await getVercelAppToken()}`
  });
}
function getRetryDelayMs(failures, error) {
  const backoffMs = Math.min(RETRY_DELAY_MS * 2 ** (failures - 1), MAX_RETRY_DELAY_MS) * (0.5 + Math.random());
  const retryAfterMs = error instanceof import_auth_errors.VercelAppTokenError && error.retryAfterMs !== void 0 ? Math.min(error.retryAfterMs, MAX_RETRY_AFTER_MS) : 0;
  return Math.max(backoffMs, retryAfterMs);
}
function parseRetryAfterMs(value) {
  if (value === null || !value.trim()) {
    return void 0;
  }
  const seconds = Number(value);
  if (Number.isFinite(seconds)) {
    return Math.max(0, seconds * 1e3);
  }
  const date = Date.parse(value);
  return Number.isNaN(date) ? void 0 : Math.max(0, date - Date.now());
}
const VERCEL_OIDC_ISSUER = "https://oidc.vercel.com";
function getOwnerId(oidcToken) {
  const payload = oidcToken.split(".")[1];
  if (!payload) {
    return void 0;
  }
  try {
    const claims = asRecord(
      JSON.parse(atob(payload.replace(/-/g, "+").replace(/_/g, "/")))
    );
    const iss = asString(claims?.iss);
    if (iss !== VERCEL_OIDC_ISSUER && !iss?.startsWith(`${VERCEL_OIDC_ISSUER}/`)) {
      return void 0;
    }
    const ownerId = asString(claims?.owner_id);
    return ownerId?.startsWith("team_") ? ownerId : void 0;
  } catch {
    return void 0;
  }
}
function untilAborted(promise, signal) {
  return new Promise((resolve, reject) => {
    const onAbort = () => reject(signal.reason);
    if (signal.aborted) {
      onAbort();
      return;
    }
    signal.addEventListener("abort", onAbort, { once: true });
    promise.then(
      (value) => {
        signal.removeEventListener("abort", onAbort);
        resolve(value);
      },
      (error) => {
        signal.removeEventListener("abort", onAbort);
        reject(error);
      }
    );
  });
}
function waitAtMost(promise, ms, fallback) {
  return new Promise((resolve, reject) => {
    const timer = setTimeout(() => resolve(fallback), ms);
    promise.then(
      (value) => {
        clearTimeout(timer);
        resolve(value);
      },
      (error) => {
        clearTimeout(timer);
        reject(error);
      }
    );
  });
}
async function readOidcToken(oidcToken) {
  const token = typeof oidcToken === "function" ? await oidcToken() : oidcToken;
  if (typeof token !== "string" || !token.trim()) {
    throw new import_auth_errors.VercelAppTokenError("The OIDC token is empty.");
  }
  return token.trim();
}
async function requestVercelAppToken({
  clientId,
  teamId,
  auth,
  signal
}) {
  const form = new URLSearchParams({
    grant_type: "client_credentials",
    client_id: clientId
  });
  if ("clientSecret" in auth) {
    form.set("client_secret", auth.clientSecret);
  } else {
    form.set("client_assertion_type", OIDC_BEARER_ASSERTION_TYPE);
    form.set("client_assertion", auth.oidcToken);
  }
  if (teamId) {
    form.set("team_id", teamId);
  }
  const response = await fetch(TOKEN_ENDPOINT, {
    method: "POST",
    headers: {
      "Content-Type": "application/x-www-form-urlencoded",
      Accept: "application/json",
      "User-Agent": `@vercel/oidc@${import_version.version}`
    },
    body: form,
    signal
  });
  let data;
  try {
    data = await response.json();
  } catch (error) {
    if (response.ok && !(error instanceof SyntaxError)) {
      throw error;
    }
    data = void 0;
  }
  if (!response.ok) {
    throw createErrorFromResponse(response, data);
  }
  if (!data || typeof data !== "object") {
    throw new import_auth_errors.VercelAppTokenError(
      "Failed to get a Vercel App token: response was not a JSON object",
      { status: response.status }
    );
  }
  const body = data;
  if (typeof body.access_token !== "string" || !body.access_token) {
    throw new import_auth_errors.VercelAppTokenError(
      "Failed to get a Vercel App token: response did not contain an access token",
      { status: response.status }
    );
  }
  if (typeof body.token_type !== "string" || body.token_type.toLowerCase() !== "bearer") {
    throw new import_auth_errors.VercelAppTokenError(
      "Failed to get a Vercel App token: response did not contain a Bearer token",
      { status: response.status }
    );
  }
  const expiresIn = typeof body.expires_in === "number" && Number.isFinite(body.expires_in) && body.expires_in > 0 ? body.expires_in : 0;
  return { accessToken: body.access_token, expiresIn };
}
function createErrorFromResponse(response, data) {
  const body = asRecord(data);
  const apiError = asRecord(body?.error);
  const code = asString(body?.error) ?? asString(apiError?.code);
  const description = asString(body?.error_description) ?? asString(apiError?.message);
  const reason = [code, description].filter(Boolean).join(": ") || response.statusText || "unknown error";
  return new import_auth_errors.VercelAppTokenError(
    `Failed to get a Vercel App token (HTTP ${response.status}): ${reason}`,
    {
      code,
      status: response.status,
      retryAfterMs: parseRetryAfterMs(response.headers.get("retry-after"))
    }
  );
}
function asRecord(value) {
  return value && typeof value === "object" ? value : void 0;
}
function asString(value) {
  return typeof value === "string" ? value : void 0;
}
// Annotate the CommonJS export names for ESM import in node:
0 && (module.exports = {
  createVercelAppAuthHeaders,
  createVercelAppTokenProvider
});
