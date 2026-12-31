export type StrikeRule = { windowDays: number; limit: number };
export type StrikeCount = {
  /// What to store: the refusals still in the window, the new one last.
  kept: Date[];
  count: number;
  /// True for the refusal that reaches the limit, not for the ones after it.
  reached: boolean;
};

/// Adds a refusal at [now] to someone's [history]. What reaching the limit
/// means (tell a moderator, suspend) is up to the app. Pure.
export function countStrikes(history: readonly Date[], now: Date, rule: StrikeRule): StrikeCount {
  const from = now.getTime() - rule.windowDays * 86_400_000;
  const kept = [...history.filter((at) => at.getTime() >= from), now];
  return { kept, count: kept.length, reached: kept.length === rule.limit };
}
