// Bundles the page script and the Vercel Blob browser upload client into one classic script, so the page
// depends on no third-party CDN and runs on iOS Safari 16.4+.
import { build } from "esbuild";
await build({
  entryPoints: ["src/app.js"], bundle: true, minify: true, format: "iife", platform: "browser",
  target: ["safari16.4", "ios16.4"], outfile: "public/app.js", logLevel: "info",
});
