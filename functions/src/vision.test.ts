import { afterEach, expect, test, vi } from "vitest";
import { screenImage } from "./index.js";

vi.mock("firebase-admin/app", () => ({ applicationDefault: () => ({ getAccessToken: async () => ({ access_token: "tok" }) }) }));
afterEach(() => vi.unstubAllGlobals());

const answer = (status: number, body: unknown) => vi.fn(async (_url: string, _init: RequestInit) => new Response(JSON.stringify(body), { status }));

test("asks the regional endpoint, with the app's own credentials, for SafeSearch only", async () => {
  const fetch = answer(200, { responses: [{ safeSearchAnnotation: { violence: "VERY_LIKELY" } }] });
  vi.stubGlobal("fetch", fetch);
  expect(await screenImage("gs://b/x", { project: "p" })).toEqual({ status: "REJECTED", reason: "VIOLENCE" });
  const [url, init] = fetch.mock.calls[0];
  expect(url).toBe("https://eu-vision.googleapis.com/v1/projects/p/locations/eu/images:annotate");
  expect(new Headers(init.headers).get("authorization")).toBe("Bearer tok");
  expect(JSON.parse(String(init.body))).toEqual({
    requests: [{ image: { source: { imageUri: "gs://b/x" } }, features: [{ type: "SAFE_SEARCH_DETECTION" }] }],
  });
});

test("an HTTP error is a failed check", async () => {
  vi.stubGlobal("fetch", answer(503, {}));
  await expect(screenImage("gs://b/x", { project: "p", retries: 0 })).rejects.toThrow("503");
});
