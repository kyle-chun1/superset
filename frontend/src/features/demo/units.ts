/** Exact by definition: 1 lb = 0.45359237 kg. */
const KILOGRAMS_PER_POUND = 0.45359237

export function kilogramsToPounds(kilograms: number): number {
  return kilograms / KILOGRAMS_PER_POUND
}
