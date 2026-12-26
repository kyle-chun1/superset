import { expect, it } from 'vitest'

import { syntheticBodyWeight } from '../src/features/demo/syntheticBodyWeight'
import { kilogramsToPounds } from '../src/features/demo/units'

it('converts kilograms to pounds', () => {
  expect(kilogramsToPounds(0.45359237)).toBe(1)
  expect(kilogramsToPounds(100)).toBeCloseTo(220.4623, 4)
})

it('generates a fixed series that keeps missing days missing', () => {
  expect(syntheticBodyWeight).toHaveLength(42)
  expect(syntheticBodyWeight[0]).toEqual({ date: '2025-01-01', kilograms: 75 })
  expect(syntheticBodyWeight.at(-1)?.date).toBe('2025-02-11')
  expect(syntheticBodyWeight.filter((day) => day.kilograms === null)).toHaveLength(4)
})
