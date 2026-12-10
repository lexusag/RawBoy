/**
 * Shot notes: what a vision model running on this computer (through Ollama) says about each photo or clip frame,
 * plus what is measured here. Only these words, never the pictures, go on to Claude, so backstage and nude work
 * never leaves the machine. Notes are cached in the browser per file and model, so a re-edit reads nothing again.
 */
export type ShotSize = 'wide' | 'medium' | 'close' | 'detail';

/** What the local model fills in. */
export interface ModelNote {
  /** One neutral sentence: who or what, doing what, where. */
  summary: string;
  shot: ShotSize;
  /** People in view. */
  people: number;
  /** One or two words: calm, playful, intense, tender… */
  mood: string;
  /** 1 (a miss: blur, eyes closed, a test shot) to 5 (a keeper). */
  quality: number;
  /** Centre of the main subject, fractions of the picture from its top-left. */
  subject: { x: number; y: number };
}

/** A note with what this computer measured. */
export interface ShotNote extends ModelNote {
  /** [dHash] of the picture, for near-duplicates. */
  hash: string;
  /** [sharpness] at [NOTE_SIDE]. */
  sharpness: number;
}

/** Long side of the picture the local model sees and the measures are taken on. */
export const NOTE_SIDE = 512;

export const DEFAULT_OLLAMA = 'http://localhost:11434';
/** A small vision model that runs on a 16 GB Mac; any Ollama vision model can be typed in. */
export const DEFAULT_MODEL = 'qwen3-vl:8b';

/**
 * The prompt for the local model. It asks for plain, neutral wording: the words go to Claude, and descriptions of
 * bodies are neither needed for editing nor wanted there.
 */
export const NOTE_PROMPT = `You help a video editor choose and order shots for a montage of a photo shoot's backstage.
Describe this picture for the editor in neutral, plain words. Name people by role (model, photographer, stylist,
make-up artist, assistant) and describe the action, setting, light and framing. Never describe bodies, nudity or
clothing in detail: say "model posing", "model in robe", "model between takes" and the like.
Answer in JSON with:
- summary: one short sentence (at most 20 words);
- shot: "wide" (the set or room), "medium" (people from the waist or knees up), "close" (a face or hands), "detail" (an object, gear, a texture);
- people: how many people are in view;
- mood: one or two words;
- quality: 1 to 5 as a keeper for the montage (1 = blurred, eyes closed, a test or accidental shot; 5 = a strong picture);
- subject: {x, y}, the centre of the main subject as fractions (0 to 1) of the width and height from the top-left.`;

/** JSON schema for Ollama's structured outputs (its `format` field). */
export const NOTE_SCHEMA = {
  type: 'object',
  properties: {
    summary: { type: 'string' },
    shot: { type: 'string', enum: ['wide', 'medium', 'close', 'detail'] },
    people: { type: 'integer' },
    mood: { type: 'string' },
    quality: { type: 'integer' },
    subject: { type: 'object', properties: { x: { type: 'number' }, y: { type: 'number' } }, required: ['x', 'y'] },
  },
  required: ['summary', 'shot', 'people', 'mood', 'quality', 'subject'],
} as const;

const clamp = (v: number, lo: number, hi: number) => Math.min(hi, Math.max(lo, v));
const num = (v: unknown, d: number) => (typeof v === 'number' && Number.isFinite(v) ? v : d);

/** Whatever the model answered, made safe to use: known shot sizes, numbers in range, short text. */
export function cleanNote(raw: unknown): ModelNote {
  const r = (raw && typeof raw === 'object' ? raw : {}) as Record<string, unknown>;
  const subject = (r.subject && typeof r.subject === 'object' ? r.subject : {}) as Record<string, unknown>;
  const shot = ['wide', 'medium', 'close', 'detail'].includes(r.shot as string) ? (r.shot as ShotSize) : 'medium';
  // Some models answer subject positions in percent.
  const frac = (v: unknown) => { const n = num(v, 0.5); return clamp(n > 1 ? n / 100 : n, 0, 1); };
  return {
    summary: String(r.summary ?? '').replace(/\s+/g, ' ').trim().slice(0, 200),
    shot,
    people: clamp(Math.round(num(r.people, 0)), 0, 50),
    mood: String(r.mood ?? '').replace(/\s+/g, ' ').trim().slice(0, 30),
    quality: clamp(Math.round(num(r.quality, 3)), 1, 5),
    subject: { x: frac(subject.x), y: frac(subject.y) },
  };
}

/** Why the local model could not be reached, in words the person can act on. */
export class LocalModelError extends Error {}

/**
 * Asks the Ollama server at [url] to describe [jpeg] (base64, no data: prefix) with [model]. Throws a
 * [LocalModelError] with a hint when the server can't be reached or the model isn't there.
 */
export async function describeWithOllama(url: string, model: string, jpeg: string, signal?: AbortSignal): Promise<ModelNote> {
  let res: Response;
  try {
    res = await fetch(`${url.replace(/\/+$/, '')}/api/chat`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({
        model,
        stream: false,
        format: NOTE_SCHEMA,
        options: { temperature: 0 },
        messages: [{ role: 'user', content: NOTE_PROMPT, images: [jpeg] }],
      }),
      signal,
    });
  } catch (e) {
    if ((e as Error).name === 'AbortError') throw e;
    throw new LocalModelError(
      `Can't reach Ollama at ${url}. Is it running? From a page that isn't on localhost, start it with OLLAMA_ORIGINS set to this page's address.`,
    );
  }
  if (!res.ok) {
    const text = await res.text().catch(() => '');
    if (res.status === 404) throw new LocalModelError(`Ollama has no model "${model}". Run: ollama pull ${model}`);
    throw new LocalModelError(`Ollama answered ${res.status}: ${text.slice(0, 200)}`);
  }
  const body = (await res.json()) as { message?: { content?: string } };
  try {
    return cleanNote(JSON.parse(body.message?.content ?? ''));
  } catch {
    throw new LocalModelError(`"${model}" did not answer in JSON. Try a vision model, e.g. ${DEFAULT_MODEL}.`);
  }
}

/** Cache key of a file's note: the file as it is, and the model that wrote it. */
export const noteKey = (f: { name: string; size: number; lastModified: number }, model: string) =>
  `montage.note.v1|${model}|${f.name}|${f.size}|${f.lastModified}`;
