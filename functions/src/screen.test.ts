import { afterEach, describe, expect, test, vi } from "vitest";
import { Annotation, screenImage, verdictOf } from "./index.js";

const uri = "gs://b/images/AVATAR/u1/a";
const answers = (...list: Array<Annotation | Error>) => {
  const annotate = vi.fn(async () => {
    const next = list.shift();
    if (next instanceof Error) throw next;
    return next ?? {};
  });
  return { annotate, opts: { project: "p", annotate, retryDelayMs: 0 } };
};
const clean = { safeSearchAnnotation: { adult: "UNLIKELY", violence: "POSSIBLE", racy: "VERY_LIKELY" } };

afterEach(() => vi.unstubAllEnvs());

describe("verdictOf", () => {
  test("only a very likely adult or violent image is refused", () => {
    expect(verdictOf({ adult: "VERY_LIKELY" })).toBe("ADULT");
    expect(verdictOf({ violence: "VERY_LIKELY" })).toBe("VIOLENCE");
    expect(verdictOf({ adult: "LIKELY", violence: "LIKELY" })).toBeNull();
    expect(verdictOf({ adult: "UNLIKELY", violence: "UNLIKELY", racy: "VERY_LIKELY" })).toBeNull();
  });

  test("no answer is a failure, never a pass", () => {
    expect(() => verdictOf(undefined)).toThrow();
    expect(() => verdictOf({})).toThrow();
    expect(() => verdictOf({ adult: "UNKNOWN", violence: "UNKNOWN" })).toThrow();
    expect(() => verdictOf({ adult: "UNLIKELY" })).toThrow();
    expect(verdictOf({ adult: "UNKNOWN", violence: "VERY_LIKELY" })).toBe("VIOLENCE");
  });
});

test("an answer in words we do not know is a failure, never a pass", () => {
  for (const odd of ["very_likely", "VERY_LIKELY ", 5 as unknown as string]) {
    expect(() => verdictOf({ adult: odd, violence: "UNLIKELY" })).toThrow();
    expect(() => verdictOf({ adult: "UNLIKELY", violence: odd })).toThrow();
  }
});

describe("screenImage", () => {
  test("clean and refused", async () => {
    const ok = answers(clean);
    expect(await screenImage(uri, ok.opts)).toEqual({ status: "CLEAN" });
    expect(ok.annotate).toHaveBeenCalledExactlyOnceWith(uri);
    expect(await screenImage(uri, answers({ safeSearchAnnotation: { adult: "VERY_LIKELY" } }).opts))
      .toEqual({ status: "REJECTED", reason: "ADULT" });
  });

  test("a file Vision cannot read is refused, without a second call", async () => {
    const bad = answers({ error: { code: 3, message: "Bad image data." } });
    expect(await screenImage(uri, bad.opts)).toEqual({ status: "REJECTED", reason: "UNREADABLE" });
    expect(bad.annotate).toHaveBeenCalledTimes(1);
  });

  test("a failed check is tried once more, then throws: it is not a verdict", async () => {
    const recovers = answers(new Error("timeout"), clean);
    expect(await screenImage(uri, recovers.opts)).toEqual({ status: "CLEAN" });
    const down = answers({ error: { code: 14, message: "unavailable" } }, new Error("timeout"));
    await expect(screenImage(uri, down.opts)).rejects.toThrow("timeout");
    expect(down.annotate).toHaveBeenCalledTimes(2);
    const once = answers(new Error("timeout"));
    await expect(screenImage(uri, { ...once.opts, retries: 0 })).rejects.toThrow();
    expect(once.annotate).toHaveBeenCalledTimes(1);
  });

  test("an empty answer throws", async () => {
    await expect(screenImage(uri, answers().opts)).rejects.toThrow();
  });

  test("the emulator never calls the paid API", async () => {
    vi.stubEnv("FUNCTIONS_EMULATOR", "true");
    const never = answers();
    expect(await screenImage(uri, never.opts)).toEqual({ status: "CLEAN" });
    expect(never.annotate).not.toHaveBeenCalled();
  });
});
