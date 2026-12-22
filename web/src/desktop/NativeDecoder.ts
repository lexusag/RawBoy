import type { SharedBuffers, SharedRef } from '@rawboy/viewer/host-tauri';
import type { Decoder } from '../engine/raw/RawWorker';
import type { InitResult, JxlPixels, OpenResult, PhotoMetadata, Request } from '../worker/protocol';
import { call, sharedBuffers } from './photos';
import { rowMemory, type RowMemory } from './RowMemory';

type Known<T> = { [K in keyof T]: T[K] extends number ? number | null : T[K] };
type Gps = NonNullable<PhotoMetadata['gps']>;

/** `Opened` in windows/src-tauri/src/photos.rs. */
interface Opened extends Omit<OpenResult, 'handle' | 'baselineExposure' | 'lensInfo' | 'lensShading' | 'metadata' | 'depthMap'> {
  photo: number;
  baselineExposure: number | null;
  lensInfo: (number | null)[];
  lensShading: number[];
  metadata: Known<Omit<PhotoMetadata, 'gps'>> & {
    gps: (Omit<Gps, 'latitude' | 'longitude' | 'altitude' | 'timeStamp'> & {
      latitude: (number | null)[]; longitude: (number | null)[]; altitude: number | null; timeStamp: (number | null)[] | null;
    }) | null;
  };
  depthMap: (Omit<NonNullable<OpenResult['depthMap']>, 'data' | 'millimetres'> & { data: SharedRef; millimetres: SharedRef | null }) | null;
}

/** JSON has no NaN: Rust sends null. */
const number = (v: number | null) => v ?? NaN;
const numbers = (v: (number | null)[]) => Float64Array.from(v, number);

/** [lists] one after the other, as bytes. */
function joined(...lists: Float32Array[]): Uint8Array<ArrayBuffer> {
  const all = new Float32Array(lists.reduce((n, l) => n + l.length, 0));
  let at = 0;
  for (const l of lists) {
    all.set(l, at);
    at += l.length;
  }
  return new Uint8Array(all.buffer);
}

/** As the Mac: a third of the cores and one per 6 GB of memory, at most 3. */
export const lanesOf = (cores: number, memory: number) => Math.max(1, Math.min(3, Math.floor(cores / 3), Math.floor(memory / 2 ** 30 / 6)));

/**
 * The page's decoder in the Windows app: raws, JPEGs and TIFFs by the native engine (windows/src-tauri/src/photos.rs), which
 * reads the file itself and keeps the photo. Pixels come in shared memory, so they are never copied. HEIC and PNG (the
 * browser decodes them), exports kept in memory, and everything where the engine can't be loaded, go to [wasm], started when first needed.
 */
export class NativeDecoder implements Decoder {
  private worker: Decoder | null = null;
  /** Null when the engine can't be used. */
  private readonly engine: Promise<InitResult | null>;
  readonly ready: Promise<InitResult>;
  lanes?: number;

  constructor(private readonly startWasm: () => Decoder, private readonly shared: SharedBuffers = sharedBuffers(), private readonly memory: RowMemory = rowMemory()) {
    this.engine = call<{ dngSdk: boolean; memory: number }>('engine').then(
      ({ dngSdk, memory }) => {
        this.lanes = lanesOf(navigator.hardwareConcurrency, memory);
        return { dngSdk, threads: true, native: true };
      },
      (e: unknown) => {
        console.warn('[decoder] no native engine, WebAssembly instead:', e);
        return null;
      },
    );
    this.ready = this.engine.then((engine) => engine ?? this.wasm.ready);
  }

  private get wasm(): Decoder {
    return (this.worker ??= this.startWasm());
  }

  async openPath(path: string, options: { extraBlack: number; draft: boolean }): Promise<OpenResult | null> {
    if (/\.(hei[cf]|hif|png)$/i.test(path) || !(await this.engine)) return null;
    const t0 = performance.now();
    const { photo, ...o } = await call<Opened>('open', { path, ...options });
    console.info(`[decoder] native ${options.draft ? 'draft' : 'open'}: ${Math.round(performance.now() - t0)} ms`);
    const { gps, ...m } = o.metadata;
    return {
      ...o,
      handle: -photo,
      baselineExposure: number(o.baselineExposure),
      lensInfo: numbers(o.lensInfo),
      lensShading: Float32Array.from(o.lensShading),
      metadata: {
        ...m,
        exposureTime: number(m.exposureTime),
        fNumber: number(m.fNumber),
        exposureBias: number(m.exposureBias),
        focalLength: number(m.focalLength),
        focalLength35mm: number(m.focalLength35mm),
        iso: number(m.iso),
        gps: gps && {
          latitude: numbers(gps.latitude),
          longitude: numbers(gps.longitude),
          latitudeRef: gps.latitudeRef,
          longitudeRef: gps.longitudeRef,
          altitude: number(gps.altitude),
          belowSeaLevel: gps.belowSeaLevel,
          ...(gps.timeStamp && { timeStamp: numbers(gps.timeStamp) }),
          dateStamp: gps.dateStamp,
        },
      },
      depthMap: o.depthMap && await this.depthMap(o.depthMap),
    };
  }

  private async depthMap({ data, millimetres, ...depth }: NonNullable<Opened['depthMap']>) {
    return {
      ...depth,
      data: new Uint8Array(await this.shared.take(data)),
      ...(millimetres && { millimetres: new Uint16Array(await this.shared.take(millimetres)) }),
    };
  }

  /** The native engine's photos and downscalers have negative numbers; everything else is the worker's. */
  async call<T>(req: Request, transfer?: Transferable[]): Promise<T> {
    if (req.op === 'decodeJxl' && (await this.engine)?.dngSdk) return (await this.jxl(req.bytes)) as T;
    if ((await this.engine) && req.op === 'downscalerCreate') return -(await call<number>('downscaler', { from: [req.inW, req.inH], to: [req.outW, req.outH] })) as T;
    if ('id' in req && req.id < 0) return (await this.downscaler(req, -req.id)) as T;
    if (!('handle' in req) || req.handle >= 0) return this.wasm.call<T>(req, transfer);
    return (await this.native(req, -req.handle)) as T;
  }

  private async native(req: Request, photo: number): Promise<unknown> {
    switch (req.op) {
      case 'close':
        return call('close', { photo });
      case 'downsample':
        return this.pixels('downsample', {
          photo, width: req.width, height: req.height, boost: req.boost, region: { x: 0, y: 0, width: req.width, height: req.height },
        });
      case 'downsampleRegion':
        return this.pixels('downsample', {
          photo, width: req.width, height: req.height, boost: req.boost, region: { x: req.ox, y: req.oy, width: req.ow, height: req.oh },
        });
      case 'copyTile':
        return this.pixels('copy_tile', { photo, region: { x: req.x, y: req.y, width: req.width, height: req.height } });
      case 'noiseLevel':
        return call('noise_level', { photo });
      case 'detectBlemishes':
        return Float32Array.from(await call<number[]>('detect_blemishes', {
          photo, maskWidth: req.maskW, maskHeight: req.maskH, faceDiameter: req.faceDiameter,
        }, joined(req.mask)));
      case 'syncHeal': {
        const { dirty, sources } = await call<{ dirty: number[] | null; sources: number[][] }>('sync_heal', {
          photo, spots: req.spots.length, strokes: req.packedStrokes.length, maskWidth: req.maskW, maskHeight: req.maskH,
        }, joined(req.spots, req.packedStrokes, req.mask));
        return Float32Array.from([...(dirty ?? [0, 0, 0, 0]), ...sources.flat()]);
      }
      default:
        throw new Error(`The native engine has no ${req.op}`);
    }
  }

  private async downscaler(req: Request, id: number): Promise<unknown> {
    switch (req.op) {
      case 'downscalerPush': {
        const { rows, release } = await this.memory.hold(req.rows);
        try {
          return await this.rows(await call('downscaler_push', { id, rows }));
        } finally {
          release();
        }
      }
      case 'downscalerFinish':
        return this.rows(await call('downscaler_finish', { id }));
      case 'release':
        return call('downscaler_drop', { id });
      default:
        throw new Error(`The native engine has no ${req.op}`);
    }
  }

  /** Null: no row is finished yet. */
  private rows = async (ref: SharedRef | null) => (ref ? new Uint16Array(await this.shared.take(ref)) : new Uint16Array());

  private async jxl(bytes: ArrayBuffer): Promise<JxlPixels> {
    const { rgba, ...size } = await call<Omit<JxlPixels, 'rgba'> & { rgba: SharedRef }>('decode_jxl', {}, bytes);
    return { ...size, rgba: new Uint8Array(await this.shared.take(rgba)) };
  }

  private async pixels(command: string, args: Record<string, unknown>): Promise<Uint16Array> {
    return new Uint16Array(await this.shared.take(await call<SharedRef>(command, args)));
  }
}
