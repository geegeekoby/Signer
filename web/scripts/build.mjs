// Bundles the page script and the Vercel Blob browser upload client into one classic script, so the page
// depends on no third-party CDN and runs on iOS Safari 16.4+.
import { build } from "esbuild";
await build({
  entryPoints: ["src/app.js"], bundle: true, minify: true, format: "iife", platform: "browser",
  target: ["safari16.4", "ios16.4"], outfile: "public/app.js", logLevel: "info",
});

// Cache-bust app.js: put a content hash into index.html's ?v=BUILD.
import { readFileSync, writeFileSync } from "node:fs";
import { createHash } from "node:crypto";
const hash = createHash("sha256").update(readFileSync("public/app.js")).digest("hex").slice(0, 12);
writeFileSync("public/index.html", readFileSync("public/index.html", "utf8").replace(/app\.js\?v=[A-Za-z0-9]+/, "app.js?v=" + hash));
