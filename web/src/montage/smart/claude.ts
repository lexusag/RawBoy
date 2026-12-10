import { EDIT_SCHEMA, EDITOR_SYSTEM, PRICE, repairEdit, type EditDecision } from './edit';

/**
 * Asks Claude for the edit, from the page, with the person's own API key (stored only in this browser). Only text
 * goes: the shot notes, the music's bars and the brief. The SDK is loaded on first use, so the page stays light
 * for everyone who doesn't use it.
 */
export const EDIT_MODEL = 'claude-opus-5-5';

/** Claude declined; the caller falls back to the edit made on this computer. */
export class EditRefused extends Error {}

export interface ClaudeEdit {
  edit: EditDecision;
  /** What it cost, USD, from the usage the API reported. */
  cost: number;
  /** The model that answered (a fallback model after a refusal). */
  model: string;
}

/**
 * The edit of [count] shots described in [request]. [baseURL] is for tests (a local stand-in for the API).
 * Throws [EditRefused] when every model declined, else the SDK's errors (bad key, no credit, network).
 */
export async function editWithClaude(apiKey: string, request: string, count: number, signal?: AbortSignal, baseURL?: string): Promise<ClaudeEdit> {
  const { default: Anthropic } = await import('@anthropic-ai/sdk');
  // The key is the person's own and stays in their browser; the page has no server to keep it on.
  const client = new Anthropic({ apiKey, dangerouslyAllowBrowser: true, ...(baseURL ? { baseURL } : {}) });
  const stream = client.beta.messages.stream(
    {
      model: EDIT_MODEL,
      max_tokens: 32000,
      system: EDITOR_SYSTEM,
      messages: [{ role: 'user', content: request }],
      thinking: { type: 'adaptive' },
      output_config: { effort: 'medium', format: { type: 'json_schema', schema: EDIT_SCHEMA } },
      // A decline on one model is retried on Anthropic's choice of fallback inside the same call.
      betas: ['server-side-fallback-2026-07-01'],
      fallbacks: 'default',
    },
    { signal },
  );
  const msg = await stream.finalMessage();
  if (msg.stop_reason === 'refusal') throw new EditRefused('Claude declined to edit these shots.');
  if (msg.stop_reason === 'max_tokens') throw new Error('Claude ran out of room before finishing the edit.');
  const text = msg.content.map((b) => (b.type === 'text' ? b.text : '')).join('');
  let parsed: unknown;
  try {
    parsed = JSON.parse(text);
  } catch {
    throw new Error('Claude answered something other than an edit.');
  }
  const u = msg.usage;
  const input = (u.input_tokens ?? 0) + (u.cache_creation_input_tokens ?? 0) * 1.25 + (u.cache_read_input_tokens ?? 0) * 0.1;
  return { edit: repairEdit(parsed, count), cost: (input * PRICE.input + (u.output_tokens ?? 0) * PRICE.output) / 1e6, model: msg.model };
}
