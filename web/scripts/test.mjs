// Bundles test/*.test.ts with esbuild (the sources import "./x.js" for "./x.ts") and runs them with node:test.
import { build } from "esbuild";
import { spawnSync } from "node:child_process";
import { readdirSync, mkdtempSync } from "node:fs";
import { join } from "node:path";
const out = mkdtempSync(join(process.cwd(), "node_modules", ".assign-test-"));
const entries = readdirSync("test").filter(f => f.endsWith(".test.ts")).map(f => join("test", f));
await build({ entryPoints: entries, bundle: true, platform: "node", format: "esm", outdir: out, outExtension: { ".js": ".mjs" }, packages: "external", logLevel: "warning" });
const r = spawnSync(process.execPath, ["--test", ...entries.map(e => join(out, e.replace(/^test\//, "").replace(/\.ts$/, ".mjs")))], { stdio: "inherit" });
process.exit(r.status ?? 1);
