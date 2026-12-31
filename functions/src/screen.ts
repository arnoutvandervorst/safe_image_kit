import { annotateWithVision } from "./vision.js";

/// A SafeSearch answer: per category UNKNOWN … VERY_LIKELY.
export type SafeSearch = { adult?: string; violence?: string; racy?: string; medical?: string; spoof?: string };
export type Annotation = { safeSearchAnnotation?: SafeSearch; error?: { code?: number; message?: string } };
export type Annotate = (gcsUri: string) => Promise<Annotation>;

export type RejectReason = "ADULT" | "VIOLENCE" | "UNREADABLE";
export type ScreenResult = { status: "CLEAN" } | { status: "REJECTED"; reason: RejectReason };

export type ScreenOptions = {
  /// The Google Cloud project that pays for Vision.
  project: string;
  /// Where Vision processes the image. Default "eu".
  location?: "eu" | "us";
  /// Per attempt. Default 15 s.
  timeoutMs?: number;
  /// Extra attempts after a failed check. Default 1.
  retries?: number;
  /// Default 1 s.
  retryDelayMs?: number;
  /// Replaces the call to Vision, for tests.
  annotate?: Annotate;
};

const kInvalidArgument = 3;
const kNotRefused = ["VERY_UNLIKELY", "UNLIKELY", "POSSIBLE", "LIKELY"];

/// Only a very likely adult or violent image is refused; "racy" would hit
/// swimwear and shirtless sports photos. No answer, UNKNOWN or a word we do not
/// know throws: that is a failed check, not a clean image. Pure.
export function verdictOf(annotation: SafeSearch | undefined): "ADULT" | "VIOLENCE" | null {
  const { adult, violence } = annotation ?? {};
  if (adult === "VERY_LIKELY") return "ADULT";
  if (violence === "VERY_LIKELY") return "VIOLENCE";
  if (![adult, violence].every((likelihood) => kNotRefused.includes(likelihood ?? ""))) {
    throw new Error("SafeSearch gave no verdict");
  }
  return null;
}

/// Checks one image in Cloud Storage (`gs://…`). A file Vision cannot read is
/// refused as UNREADABLE. Throws when the check itself failed: what that means
/// (retry the event, wait for review) is up to the app. The Functions emulator
/// always answers CLEAN and calls nothing. Cost: 1 Vision unit per attempt.
export async function screenImage(gcsUri: string, options: ScreenOptions): Promise<ScreenResult> {
  if (process.env.FUNCTIONS_EMULATOR === "true") return { status: "CLEAN" };
  const { retries = 1, retryDelayMs = 1_000 } = options;
  const annotate = options.annotate ?? annotateWithVision(options);
  for (let attempt = 0; ; attempt++) {
    try {
      const answer = await annotate(gcsUri);
      if (answer.error?.code === kInvalidArgument) return { status: "REJECTED", reason: "UNREADABLE" };
      if (answer.error) throw new Error(`Vision error ${answer.error.code}: ${answer.error.message}`);
      const reason = verdictOf(answer.safeSearchAnnotation);
      return reason ? { status: "REJECTED", reason } : { status: "CLEAN" };
    } catch (error) {
      if (attempt >= retries) throw error;
      await new Promise((resolve) => setTimeout(resolve, retryDelayMs));
    }
  }
}
