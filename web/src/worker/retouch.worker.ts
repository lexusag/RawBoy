/// <reference lib="webworker" />
// Runs Portrait retouch analysis (PortraitRetouch.analyzePortrait / buildRetouchMap) off the page's thread.
import type { PreviewImage } from '../engine/gl/PreviewImage';
import { analyzePortrait, buildRetouchMap, type PortraitBasis, type PortraitWeights } from '../engine/retouch/PortraitRetouch';
import type { SkinMask } from '../engine/retouch/SkinMask';

type Msg =
  | { op: 'analyze'; id: number; preview: PreviewImage; skin: SkinMask }
  | { op: 'build'; id: number; preview: PreviewImage; skin: SkinMask; weights: number | PortraitWeights };

function basisTransfers(b: PortraitBasis): Transferable[] {
  return [
    b.fullMask.buffer,
    b.scene.buffer,
    b.lin.buffer,
    b.coreKeep.buffer,
    b.spotMask.buffer,
    b.spotRank.buffer,
    b.spotL.buffer,
    b.spotA.buffer,
    b.spotB.buffer,
    b.evenL.buffer,
    b.redA.buffer,
    b.redB.buffer,
    b.underEyeL.buffer,
    b.underEyeA.buffer,
    b.underEyeB.buffer,
    b.linesL.buffer,
    b.shineL.buffer,
    b.shineA.buffer,
    b.shineB.buffer,
  ];
}

self.onmessage = (ev: MessageEvent<Msg>) => {
  const msg = ev.data;
  try {
    if (msg.op === 'analyze') {
      const basis = analyzePortrait(msg.preview, msg.skin);
      self.postMessage({ id: msg.id, result: basis }, basis ? basisTransfers(basis) : []);
    } else {
      const map = buildRetouchMap(msg.preview, msg.skin, msg.weights);
      self.postMessage({ id: msg.id, result: map }, map ? [map.data.buffer] : []);
    }
  } catch (e) {
    self.postMessage({ id: msg.id, error: e instanceof Error ? e.message : String(e) });
  }
};
