import { expect, it } from 'vitest';
import { FilmstripSelection } from '../FilmstripSelection';

// The Mac's FilmstripSelectionTests.swift, case by case.
const files = [1, 2, 3, 4, 5, 6].map((i) => `C:\\photos\\DSCF000${i}.RAF`);
const none = new FilmstripSelection();

it('a plain click clears the pick', () => {
  const s = none.click(files[2], 'ctrl', files, files[0]);
  expect(s.batch(files)).toHaveLength(2);
  expect(s.click(files[4], 'plain', files, files[0]).batch(files)).toEqual([]);
});

it('Ctrl-click starts from the open photo, and toggles', () => {
  let s = none.click(files[3], 'ctrl', files, files[1]);
  expect(s.batch(files)).toEqual([files[1], files[3]]);
  s = s.click(files[5], 'ctrl', files, files[1]);
  expect(s.batch(files)).toEqual([files[1], files[3], files[5]]);
  s = s.click(files[3], 'ctrl', files, files[1]);
  expect(s.batch(files)).toEqual([files[1], files[5]]);
});

it('one picked photo is no batch', () => {
  const s = none.click(files[3], 'ctrl', files, files[3]);
  expect(s.has(files[3])).toBe(true);
  expect(s.batch(files)).toEqual([]);
});

it('Shift-click picks the run from the last click', () => {
  let s = none.click(files[1], 'plain', files, null).click(files[4], 'shift', files, files[1]);
  expect(s.batch(files)).toEqual(files.slice(1, 5));
  // From the same anchor the other way: the run replaces the last one.
  s = s.click(files[0], 'shift', files, files[1]);
  expect(s.batch(files)).toEqual(files.slice(0, 2));
});

it('Shift-click without an anchor starts from the open photo', () => {
  expect(none.click(files[2], 'shift', files, files[5]).batch(files)).toEqual(files.slice(2));
});

it('picks all, and lets go of photos gone from the folder', () => {
  const s = none.all(files);
  expect(s.batch(files)).toEqual(files);
  const left = files.slice(0, 3);
  expect(s.keep(left).batch(left)).toEqual(left);
});
