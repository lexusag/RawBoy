import { FilmLooks } from './looks/FilmLooks';
import { Looks, type Look } from './looks/Look';
import { DEFAULT_STRENGTH, NO_ADJUSTMENTS, type Adjustments } from './looks/LookApplier';

/** What "Reset all photos" puts every photo back to: a look, a film stock, or no look (Natural, the auto develop alone). */
export type ResetTarget = { kind: 'look' | 'film'; look: Look } | { kind: 'asIs' };

/** What the reset dialog offers first. */
export const RESET_LOOK = Looks.PORTRA_400;
export const RESET_FILM = FilmLooks.PORTRA_400;

export const resetName = (target: ResetTarget) => (target.kind === 'asIs' ? 'As is' : target.look.name);

interface Resettable {
  look: Look;
  mode: 'looks' | 'film';
  filmLook: Look;
  strength: number;
  adjust: Adjustments;
}

/**
 * "Reset all photos" (port of the Mac's AutoReset.swift): what a photo carries on top of its look is cleared: a RawBoy
 * preset or edits, Strength (back to the default), film leaks, healing brush strokes, and every adjustment, crop and rotation included. Its auto
 * develop is its analysis and stays, and so does its lens preset choice.
 */
export function resetTo<P extends Resettable>(p: P, target: ResetTarget) {
  return {
    ...p,
    ...(target.kind === 'film' ? { mode: 'film' as const, filmLook: target.look } : { mode: 'looks' as const, look: target.kind === 'look' ? target.look : Looks.NATURAL }),
    strength: DEFAULT_STRENGTH,
    adjust: NO_ADJUSTMENTS,
    preset: null,
    edits: null,
    filmLeaks: undefined,
    healSpots: undefined,
    looksApplied: true,
  };
}
