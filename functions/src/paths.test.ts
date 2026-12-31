import { describe, expect, test } from "vitest";
import { parseImagePath, urlMatchesPath } from "./index.js";

describe("parseImagePath", () => {
  test("with and without an owner", () => {
    expect(parseImagePath("images/AVATAR/u1/abc")).toEqual({ type: "AVATAR", uid: "u1", name: "abc" });
    expect(parseImagePath("images/AVATAR/abc")).toEqual({ type: "AVATAR", uid: null, name: "abc" });
  });

  test("anything else is not an upload of the kit", () => {
    for (const path of ["images/AVATAR", "images/A/u/b/c", "other/A/u/b", "images//u/b", "images/A/u/", ""]) {
      expect(parseImagePath(path)).toBeNull();
    }
  });
});

describe("urlMatchesPath", () => {
  const bucket = "my-app.appspot.com";
  const path = "images/PHOTO/u1/abc";
  const real = `https://firebasestorage.googleapis.com/v0/b/${bucket}/o/images%2FPHOTO%2Fu1%2Fabc?alt=media&token=t`;

  test("the download URL of the checked path matches", () => {
    expect(urlMatchesPath(real, bucket, path, false)).toBe(true);
    expect(urlMatchesPath(real.replace(".com/", ".com:443/"), bucket, path, false)).toBe(true);
  });

  test("another host, bucket or path does not", () => {
    expect(urlMatchesPath(real.replace("firebasestorage.googleapis.com", "evil.example"), bucket, path, false)).toBe(false);
    expect(urlMatchesPath(real.replace("https:", "http:"), bucket, path, false)).toBe(false);
    expect(urlMatchesPath(real.replace(bucket, "other-bucket"), bucket, path, false)).toBe(false);
    expect(urlMatchesPath(real, bucket, "images/PHOTO/u1/other", false)).toBe(false);
    expect(urlMatchesPath("not a url", bucket, path, false)).toBe(false);
    expect(urlMatchesPath(real, bucket, "", false)).toBe(false);
  });

  test("the emulator host only counts under the emulator", () => {
    const local = `http://127.0.0.1:9199/v0/b/${bucket}/o/images%2FPHOTO%2Fu1%2Fabc?alt=media&token=t`;
    expect(urlMatchesPath(local, bucket, path, true)).toBe(true);
    expect(urlMatchesPath(local, bucket, path, false)).toBe(false);
  });
});
