/**
 * Reads a RawBoy Video take's `take.wav` (16-bit PCM) and lines it up with frame 0, as the phone's
 * `DngFrameExporter.writeSyncedWav` does: a negative offset (audio started first) trims, a positive one pads silence.
 */
export interface TakeAudio {
  sampleRate: number;
  channels: number;
  /** Interleaved 16-bit samples, sample 0 = frame 0's time. */
  samples: Int16Array;
}

export async function readWav(file: Blob, audioOffsetUs: number): Promise<TakeAudio> {
  const head = new DataView(await file.slice(0, Math.min(file.size, 4096)).arrayBuffer());
  const tag = (o: number) => String.fromCharCode(head.getUint8(o), head.getUint8(o + 1), head.getUint8(o + 2), head.getUint8(o + 3));
  if (head.byteLength < 12 || tag(0) !== 'RIFF' || tag(8) !== 'WAVE') throw new Error('take.wav is not a WAV file.');
  let channels = 0, sampleRate = 0, bits = 0, dataAt = -1, dataLen = 0;
  for (let o = 12; o + 8 <= head.byteLength;) {
    const id = tag(o), len = head.getUint32(o + 4, true);
    if (id === 'fmt ') {
      channels = head.getUint16(o + 10, true);
      sampleRate = head.getUint32(o + 12, true);
      bits = head.getUint16(o + 22, true);
    } else if (id === 'data') {
      dataAt = o + 8;
      // A take cut off by a crash or an unplugged drive may still say 0: use what is there.
      dataLen = len > 0 && dataAt + len <= file.size ? len : file.size - dataAt;
      break;
    }
    o += 8 + len + (len & 1);
  }
  if (dataAt < 0 || bits !== 16 || channels < 1 || sampleRate < 1) throw new Error('take.wav: only 16-bit PCM is read.');
  const frameBytes = channels * 2;
  const shift = Math.round((audioOffsetUs / 1e6) * sampleRate);
  const usable = Math.floor(dataLen / frameBytes) * frameBytes;
  const trim = shift < 0 ? Math.min(usable, -shift * frameBytes) : 0;
  const pad = shift > 0 ? shift * channels : 0;
  const bytes = await file.slice(dataAt + trim, dataAt + usable).arrayBuffer();
  const samples = new Int16Array(pad + bytes.byteLength / 2);
  const v = new DataView(bytes);
  for (let i = 0; i < bytes.byteLength / 2; i++) samples[pad + i] = v.getInt16(i * 2, true);
  return { sampleRate, channels, samples };
}
