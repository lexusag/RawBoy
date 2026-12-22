import { SharedBuffers } from '@rawboy/viewer/host-tauri';
import { invoke } from '@tauri-apps/api/core';

/**
 * Calls a command of windows/src-tauri/src/photos.rs, exports.rs or ai.rs. [body]: bytes sent as they are, with [args] in a header; else
 * [args] go as JSON.
 */
export async function call<T>(command: string, args: Record<string, unknown> = {}, body?: ArrayBuffer | Uint8Array<ArrayBuffer>): Promise<T> {
  const name = `plugin:photos|${command}`;
  try {
    return await (body ? invoke<T>(name, body, { headers: { args: ascii(JSON.stringify(args)) } }) : invoke<T>(name, args));
  } catch (e) {
    throw new Error((e as { message?: string }).message ?? String(e));
  }
}

/** A header takes only ASCII, and a path may have more: JSON can spell it out. */
const ascii = (json: string) => json.replace(/[^\x20-\x7e]/g, (c) => `\\u${c.charCodeAt(0).toString(16).padStart(4, '0')}`);

let buffers: SharedBuffers | null = null;

/** The page's only one: another would hold on to everything sent to this one. */
export const sharedBuffers = () => (buffers ??= new SharedBuffers());
