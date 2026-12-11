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
var oidc_token_from_file_exports = {};
__export(oidc_token_from_file_exports, {
  oidcTokenFromFile: () => oidcTokenFromFile
});
module.exports = __toCommonJS(oidc_token_from_file_exports);
var import_promises = require("node:fs/promises");
var import_auth_errors = require("./auth-errors");
function oidcTokenFromFile(filePath) {
  if (!filePath) {
    throw new TypeError("`filePath` is required.");
  }
  let pendingRead;
  return () => {
    pendingRead ??= readTokenFile(filePath).finally(() => {
      pendingRead = void 0;
    });
    return pendingRead;
  };
}
async function readTokenFile(filePath) {
  const token = (await (0, import_promises.readFile)(filePath, "utf8")).trim();
  if (!token) {
    throw new import_auth_errors.VercelAppTokenError(`The OIDC token file is empty: ${filePath}`);
  }
  return token;
}
// Annotate the CommonJS export names for ESM import in node:
0 && (module.exports = {
  oidcTokenFromFile
});
