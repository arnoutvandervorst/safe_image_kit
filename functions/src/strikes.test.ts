import { expect, test } from "vitest";
import { countStrikes } from "./index.js";

const now = new Date("2027-03-31T12:00:00Z");
const daysAgo = (days: number) => new Date(now.getTime() - days * 86_400_000);
const rule = { windowDays: 30, limit: 3 };

test("the new refusal counts; the limit is reached once, not again after it", () => {
  expect(countStrikes([], now, rule)).toEqual({ kept: [now], count: 1, reached: false });
  expect(countStrikes([daysAgo(1)], now, rule)).toMatchObject({ count: 2, reached: false });
  expect(countStrikes([daysAgo(2), daysAgo(1)], now, rule)).toMatchObject({ count: 3, reached: true });
  expect(countStrikes([daysAgo(3), daysAgo(2), daysAgo(1)], now, rule)).toMatchObject({ count: 4, reached: false });
});

test("a refusal older than the window is dropped", () => {
  expect(countStrikes([daysAgo(31), daysAgo(1)], now, rule)).toEqual({
    kept: [daysAgo(1), now], count: 2, reached: false,
  });
  expect(countStrikes([daysAgo(30), daysAgo(1)], now, rule)).toMatchObject({ count: 3, reached: true });
});

test("with the date of the last report: at most one report per window", () => {
  const history = [daysAgo(29), daysAgo(28)];
  expect(countStrikes(history, now, rule).reached).toBe(true);
  expect(countStrikes(history, now, rule, daysAgo(28)).reached).toBe(false);
  expect(countStrikes(history, now, rule, daysAgo(31)).reached).toBe(true);
  expect(countStrikes([daysAgo(29), daysAgo(2), daysAgo(1)], now, rule, daysAgo(31)).reached).toBe(true);
  expect(countStrikes([daysAgo(1)], now, rule, daysAgo(31)).reached).toBe(false);
});
