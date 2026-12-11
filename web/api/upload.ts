// Token endpoint for direct browser -> Vercel Blob IPA uploads (bypasses the 4.5 MB function body limit).
import { handleUpload, type HandleUploadBody } from "@vercel/blob/client";
import { json, isOwner, errMsg } from "./_lib/http.js";

export async function POST(req: Request) {
  const body = (await req.json()) as HandleUploadBody;
  if (body.type === "blob.generate-client-token" && !isOwner(req)) return json({ error: "Not signed in" }, 401);
  try {
    const r = await handleUpload({
      body, request: req,
      onBeforeGenerateToken: async (pathname) => {
        if (!pathname.startsWith("uploads/") || !pathname.endsWith(".ipa")) throw new Error("Only .ipa uploads");
        return { addRandomSuffix: true, maximumSizeInBytes: 4 * 1024 * 1024 * 1024, validUntil: Date.now() + 3600_000 };
      },
      onUploadCompleted: async () => {},
    });
    return json(r);
  } catch (e) { return json({ error: errMsg(e) }, 400); }
}
