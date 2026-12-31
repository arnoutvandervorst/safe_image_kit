export type StrikeRule = { windowDays: number; limit: number };
export type StrikeCount = {
  /// What to store: the refusals still in the window, the new one last.
  kept: Date[];
  count: number;
  /// Time to act: the limit is reached and was not yet reported.
  reached: boolean;
};

/// Adds a refusal at [now] to someone's [history]. What reaching the limit
/// means (tell a moderator, suspend) is up to the app. Store the date whenever
/// `reached` is true and pass it back as [lastReached]: then it is true at most
/// once per window. Without it, old refusals that expire one by one make the
/// count reach the limit again. Pure.
export function countStrikes(history: readonly Date[], now: Date, rule: StrikeRule, lastReached?: Date | null): StrikeCount {
  const from = now.getTime() - rule.windowDays * 86_400_000;
  const kept = [...history.filter((at) => at.getTime() >= from), now];
  const reached = lastReached
    ? kept.length >= rule.limit && lastReached.getTime() < from
    : kept.length === rule.limit;
  return { kept, count: kept.length, reached };
}
