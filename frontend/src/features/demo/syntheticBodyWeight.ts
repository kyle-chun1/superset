/**
 * Synthetic body weight for demonstrating the design system. These numbers come
 * from a formula. They are not measurements of any person.
 *
 * Values are in kilograms, the internal unit, and null marks a missing day.
 */
const DAYS = 42
const MISSING_DAYS = new Set([9, 10, 23, 34])
const START = Date.UTC(2025, 0, 1)
const DAY_MS = 86_400_000

export interface SyntheticObservation {
  date: string
  kilograms: number | null
}

export const syntheticBodyWeight: SyntheticObservation[] = Array.from(
  { length: DAYS },
  (_, day) => ({
    date: new Date(START + day * DAY_MS).toISOString().slice(0, 10),
    kilograms: MISSING_DAYS.has(day)
      ? null
      : 75 - 0.03 * day + 0.35 * Math.sin(day * 1.9) + 0.2 * Math.sin(day * 0.7),
  }),
)
