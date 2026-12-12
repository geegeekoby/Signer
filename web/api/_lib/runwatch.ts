// Part of Assign (GPL-3.0-or-later). Notices a signing job whose GitHub run died (or never started) without calling back,
// so the page shows a failure within about a minute instead of waiting forever.

export type RunInfo = { id: number; status: string; conclusion: string | null; display_title?: string; updated_at?: string; html_url?: string };
export type WatchJob = { status: string; created: number; queuedAt?: number };

export const NO_RUN_MS = 90_000;        // GitHub should have created the run by now
export const NOT_STARTED_MS = 3 * 60_000; // run exists but no runner picked it up
export const OVERALL_MS = 15 * 60_000;    // signing normally takes about 2 minutes
export const NO_CALLBACK_GRACE_MS = 45_000;

/** Returns an error message if the job should be marked failed, otherwise null. `detail` is why a completed run failed, if known. */
export function judgeRun(job: WatchJob, id: string, runs: RunInfo[] | null, now: number, detail?: string): string | null {
  if (job.status !== "queued" && job.status !== "signing") return null;
  const age = now - (job.queuedAt ?? job.created);
  const run = runs?.find((r) => (r.display_title || "").includes(id));
  if (run) {
    if (run.status === "completed") {
      if (run.conclusion === "success") {
        const done = run.updated_at ? Date.parse(run.updated_at) : now;
        return now - done > NO_CALLBACK_GRACE_MS ? "The signing run finished but never reported back to the web app. Open the run log, then try again." : null;
      }
      return "Signing failed on GitHub (" + (run.conclusion || "no result") + "): " + (detail || "see the run log");
    }
    if (run.status === "queued" && age > NOT_STARTED_MS) return "GitHub hasn't started the signing job after " + Math.round(age / 60000) + " minutes (no runner picked it up).";
  } else if (runs && age > NO_RUN_MS) return "GitHub never created a signing run for this job. Check the GITHUB_DISPATCH_TOKEN and the Actions tab, then try again.";
  if (age > OVERALL_MS) return "Signing didn't finish within " + Math.round(OVERALL_MS / 60000) + " minutes. Try again.";
  return null;
}

const gh = (path: string, token: string) => fetch("https://api.github.com" + path, {
  signal: AbortSignal.timeout(8000),
  headers: { authorization: "Bearer " + token, accept: "application/vnd.github+json", "x-github-api-version": "2022-11-28", "user-agent": "signer-web" },
});

/** Why did this run fail? A job that never started (billing, spending limit, runner outage) has no steps; GitHub explains it in an annotation. */
export async function explainRun(repo: string, runId: number, token: string): Promise<string> {
  try {
    const jr = await gh("/repos/" + repo + "/actions/runs/" + runId + "/jobs", token);
    const jobs = ((await jr.json()) as any).jobs as any[] | undefined;
    const j = jobs?.find((x) => x.conclusion === "failure") || jobs?.[0];
    if (!j) return "see the run log";
    const failedStep = j.steps?.find((s: any) => s.conclusion === "failure");
    if (failedStep) return "step \"" + failedStep.name + "\" failed";
    const ar = await gh("/repos/" + repo + "/check-runs/" + j.id + "/annotations", token);
    const msg = ar.ok ? (((await ar.json()) as any[])[0]?.message as string | undefined) : undefined;
    return "the job never started" + (msg ? ": " + msg.slice(0, 300) : " (GitHub declined to run it; this is usually an Actions billing or spending-limit problem)");
  } catch { return "see the run log"; }
}

export async function watchJob(job: WatchJob, id: string, repo: string, token: string | undefined, now = Date.now()): Promise<string | null> {
  if (job.status !== "queued" && job.status !== "signing") return null;
  let runs: RunInfo[] | null = null;
  if (token) {
    try {
      const r = await gh("/repos/" + repo + "/actions/workflows/web-sign.yml/runs?event=workflow_dispatch&per_page=30", token);
      if (r.ok) runs = ((await r.json()) as any).workflow_runs as RunInfo[];
    } catch { /* GitHub unreachable: fall back to the time limit only */ }
  }
  let err = judgeRun(job, id, runs, now);
  if (err && runs) {
    const run = runs.find((r) => (r.display_title || "").includes(id));
    if (run && run.status === "completed" && run.conclusion !== "success") err = judgeRun(job, id, runs, now, await explainRun(repo, run.id, token!));
  }
  return err;
}
