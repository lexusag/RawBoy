import { expect, it } from 'vitest';
import { gridStep } from './gridStep';

it('arrows move through the rows of the grid and stop at its edges', () => {
  const tops = [0, 0, 0, 90, 90, 90, 180]; // rows of 3, the last with one photo
  expect(gridStep(tops, -1, 'ArrowDown')).toBe(0);
  expect([gridStep(tops, 0, 'ArrowLeft'), gridStep(tops, 2, 'ArrowRight'), gridStep(tops, 6, 'ArrowRight')]).toEqual([0, 3, 6]);
  expect([gridStep(tops, 1, 'ArrowDown'), gridStep(tops, 4, 'ArrowUp'), gridStep(tops, 1, 'ArrowUp')]).toEqual([4, 1, 1]);
  expect([gridStep(tops, 5, 'ArrowDown'), gridStep(tops, 6, 'ArrowDown')]).toEqual([6, 6]);
});
