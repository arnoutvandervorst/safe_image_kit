export type ImagePath = { type: string; uid: string | null; name: string };

/// The parts of an upload's path: `images/{type}/{uid}/{name}`, or the older
/// `images/{type}/{name}` without an owner. Null for any other path.
export function parseImagePath(path: string): ImagePath | null {
  const [root, type, ...rest] = path.split("/");
  if (root !== "images" || !type || rest.length < 1 || rest.length > 2 || rest.includes("")) return null;
  return rest.length === 2 ? { type, uid: rest[0], name: rest[1] } : { type, uid: null, name: rest[0] };
}

/// Whether [url] is the Storage download URL of [fullPath] in [bucket]. An app
/// that stores a url next to the checked path must test this, or a client can
/// have one image checked and show another.
export function urlMatchesPath(url: string, bucket: string, fullPath: string, emulator: boolean): boolean {
  if (fullPath === "" || !URL.canParse(url)) return false;
  const parsed = new URL(url);
  const hostOk =
    (parsed.protocol === "https:" && parsed.hostname === "firebasestorage.googleapis.com") ||
    (emulator && ["127.0.0.1", "localhost", "10.0.2.2"].includes(parsed.hostname));
  return hostOk && parsed.pathname === `/v0/b/${bucket}/o/${encodeURIComponent(fullPath)}`;
}
