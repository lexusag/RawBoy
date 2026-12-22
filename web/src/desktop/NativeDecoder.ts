import { SharedBuffers, type SharedRef } from '@rawboy/viewer/host-tauri';
import { invoke } from '@tauri-apps/api/core';
import type { Decoder } from '../engine/raw/RawWorker';
import type { InitResult, OpenResult, PhotoMetadata, Request } from '../worker/protocol';

type Known<T> = { [K in keyof T]: T[K] extends number ? number | null : T[K] };
type Gps = NonNullable<PhotoMetadata['gps']>;

/** `Opened` in windows/src-tauri/src/photos.rs. */
interface Opened extends Omit<OpenResult, 'handle' | 'fullWidth' | 'fullHeight' | 'baselineExposure' | 'lensInfo' | 'lensShading' | 'metadata' | 'depthMap'> {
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

async function call<T>(command: string, args: Record<string, unknown> = {}): Promise<T> {
  try {
    return await invoke<T>(`plugin:photos|${command}`, args);
  } catch (e) {
    throw new Error((e as { message?: string }).message ?? String(e));
  }
}

/**
 * The page's decoder in the Windows app: raws, JPEGs and TIFFs by the native engine (windows/src-tauri/src/photos.rs), which
 * reads the file itself and keeps the photo. Pixels come in shared memory, so they are never copied. What the engine
 * doesn't do yet, and everything where it can't be loaded, goes to [wasm].
 */
export class NativeDecoder implements Decoder {
  /** Null when the engine can't be used. */
  private readonly engine: Promise<InitResult | null>;
  readonly ready: Promise<InitResult>;

  constructor(private readonly wasm: Decoder, private readonly shared = new SharedBuffers()) {
    this.engine = call<{ dngSdk: boolean }>('engine').then(
      ({ dngSdk }) => ({ dngSdk, threads: true }),
      (e: unknown) => {
        console.warn('[decoder] no native engine, WebAssembly instead:', e);
        return null;
      },
    );
    this.ready = this.engine.then((engine) => engine ?? wasm.ready);
  }

  async openPath(path: string, { extraBlack, draft }: { extraBlack: number; draft: boolean }): Promise<OpenResult | null> {
    // HEIC and PNG are the browser's to decode. Healing needs the whole worker protocol: WN.4.
    if (draft || extraBlack !== 0 || /\.(hei[cf]|hif|png)$/i.test(path) || !(await this.engine)) return null;
    const t0 = performance.now();
    const { photo, ...o } = await call<Opened>('open', { path });
    console.info(`[decoder] native open: ${Math.round(performance.now() - t0)} ms`);
    const { gps, ...m } = o.metadata;
    return {
      ...o,
      handle: -photo,
      fullWidth: o.width,
      fullHeight: o.height,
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

  /** The native engine's photos have negative handles; everything else is the worker's. */
  async call<T>(req: Request, transfer?: Transferable[]): Promise<T> {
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
      default:
        throw new Error(`The native engine has no ${req.op} yet`);
    }
  }

  private async pixels(command: string, args: Record<string, unknown>): Promise<Uint16Array> {
    return new Uint16Array(await this.shared.take(await call<SharedRef>(command, args)));
  }
}
