// Part of Assign (GPL-3.0-or-later). Decides what to do with the runner's final callback, whatever state the job record is in.
// Storage reads can be stale (a Blob overwrite takes a moment to show up), and the status poller / watchdog also write job records,
// so the runner's callback must not depend on the record being exactly "signing".

export type RunnerBody = { url?: string; error?: string };
export type JobLike = { status: string };
export type Decision = { action: "reject" } | { action: "ack" } | { action: "fail"; error: string } | { action: "succeed"; url: string };

/** A URL the runner could only have produced by uploading this job's IPA to our Blob store. */
export const signedIpaUrl = (id: string) => new RegExp("^https://[a-z0-9]+\\.public\\.blob\\.vercel-storage\\.com/signed/" + id + "/[A-Za-z0-9_-]+/app\\.ipa$");
export const validIpaUrl = (id: string, url: unknown): url is string => typeof url === "string" && signedIpaUrl(id).test(url);

export function decideRunnerPost(job: JobLike | null, id: string, b: RunnerBody): Decision {
  if (!job) return { action: "reject" };
  const ok = !b.error && validIpaUrl(id, b.url);
  switch (job.status) {
    case "queued": case "signing": // "queued" can be a stale read of "signing"
      return ok ? { action: "succeed", url: b.url! } : { action: "fail", error: b.error || "Signing failed" };
    case "failed": // the watchdog (or an earlier error report) may have given up; a genuine success with a valid URL wins
      return ok ? { action: "succeed", url: b.url! } : { action: "ack" };
    case "done": return { action: "ack" }; // never let a late failure report overwrite a success (or redo it)
    default: return { action: "reject" };
  }
}
