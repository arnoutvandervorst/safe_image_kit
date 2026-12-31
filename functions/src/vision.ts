import { applicationDefault } from "firebase-admin/app";
import type { Annotate, Annotation, ScreenOptions } from "./screen.js";

/// SafeSearch over REST: one call needs no client library, which keeps cold
/// starts short. Vision reads the file from the bucket itself.
export function annotateWithVision({ project, location = "eu", timeoutMs = 15_000 }: ScreenOptions): Annotate {
  const url = `https://${location}-vision.googleapis.com/v1/projects/${project}/locations/${location}/images:annotate`;
  return async (imageUri) => {
    const { access_token: token } = await applicationDefault().getAccessToken();
    const response = await fetch(url, {
      method: "POST",
      headers: { authorization: `Bearer ${token}`, "content-type": "application/json" },
      body: JSON.stringify({ requests: [{ image: { source: { imageUri } }, features: [{ type: "SAFE_SEARCH_DETECTION" }] }] }),
      signal: AbortSignal.timeout(timeoutMs),
    });
    if (!response.ok) throw new Error(`Vision answered ${response.status}`);
    const { responses } = (await response.json()) as { responses?: Annotation[] };
    return responses?.[0] ?? {};
  };
}
