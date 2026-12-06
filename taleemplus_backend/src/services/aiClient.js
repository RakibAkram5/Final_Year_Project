/**
 * The one AI provider layer for TaleemPlus (server-side only).
 *
 * Every AI feature (notes summarization, OCR of images/scans, exam question
 * generation and answer grading) calls the functions here. No other module
 * talks to an AI API. Keys never leave the backend: the Flutter app calls
 * TaleemPlus routes, which call the providers from here.
 *
 * Chat providers (OpenAI-compatible chat-completions APIs), in order:
 *   1. Groq         AI_API_KEY, AI_BASE_URL (default https://api.groq.com/openai/v1),
 *                   AI_MODEL (default openai/gpt-oss-120b). Fast. Free tier: 8,000 tokens per minute.
 *   2. Gemini       GEMINI_API_KEY, GEMINI_MODEL, GEMINI_BASE_URL (default the Gemini
 *                   OpenAI-compatible endpoint). Long context. Used for requests too
 *                   big for Groq, and as the fallback when Groq is rate-limited, too
 *                   large, timed out or unavailable.
 *
 * Vision (OCR of photos and scanned pages) uses Gemini image input
 * (GEMINI_VISION_MODEL, default GEMINI_MODEL). Without Gemini, the app reads
 * images on the device (ML Kit / Tesseract.js) and says so.
 *
 * Hugging Face is not used: its Inference Providers need paid credits.
 *
 * When no provider is set, `isConfigured()` is false. The routes then answer
 * 501 AI_NOT_CONFIGURED and the app shows a clearly labelled offline result.
 * Nothing is ever invented on failure: errors carry a status and a code.
 *
 *   AI_TIMEOUT_MS   per request, default 60000
 *   AI_RETRIES      retries on 5xx and timeouts per provider, default 1
 */

const env = (name, fallback = '') => (process.env[name] || '').trim() || fallback;
const timeoutMs = () => Number(env('AI_TIMEOUT_MS', '60000'));
const retries = () => Math.max(0, Number(env('AI_RETRIES', '1')));

/** Chat providers. `maxRequestTokens` is the largest request (prompt + output) the provider accepts. */
const PROVIDERS = [
  {
    name: 'groq',
    key: () => env('AI_API_KEY') || env('AI_GATEWAY_API_KEY'),
    base: () => env('AI_BASE_URL', 'https://api.groq.com/openai/v1'),
    model: () => env('AI_MODEL', 'openai/gpt-oss-120b'),
    maxRequestTokens: () => Number(env('AI_MAX_REQUEST_TOKENS', '7500')),
  },
  {
    name: 'gemini',
    key: () => env('GEMINI_API_KEY'),
    base: () => env('GEMINI_BASE_URL', 'https://generativelanguage.googleapis.com/v1beta/openai'),
    model: () => env('GEMINI_MODEL', 'gemini-flash-lite-latest'),
    maxRequestTokens: () => Number(env('GEMINI_MAX_REQUEST_TOKENS', '250000')),
  },
];

/** The configured chat providers, in routing order. */
const chatProviders = () => PROVIDERS.filter((p) => p.key());
const providerByName = (name) => chatProviders().find((p) => p.name === name) || null;
const geminiProvider = () => PROVIDERS.find((p) => p.name === 'gemini');

/** Chat (summaries, questions, grading) is available. */
const isConfigured = () => chatProviders().length > 0;
/** Image input (OCR of photos and scans) needs Gemini. */
const hasVision = () => Boolean(geminiProvider().key());
const visionModel = () => (hasVision() ? env('GEMINI_VISION_MODEL', geminiProvider().model()) : null);
const provider = () => chatProviders()[0]?.name || null;
const chatModel = () => chatProviders()[0]?.model() || null;
/** The largest request any configured provider accepts. */
const maxRequestTokens = () => Math.max(0, ...chatProviders().map((p) => p.maxRequestTokens()));

/**
 * Conservative token estimate. Latin text runs about 4 characters per token.
 * Urdu/Arabic script is far denser in tokens, so it is counted at 1.3
 * characters per token.
 */
function estimateTokens(text) {
  const s = String(text || '');
  const dense = (s.match(/[؀-ۿݐ-ݿﭐ-﷿ﹰ-﻿]/g) || []).length;
  return Math.ceil((s.length - dense) / 3.5 + dense / 1.3) + 8;
}
const messagesTokens = (messages) => messages.reduce((n, m) => n + estimateTokens(
  typeof m.content === 'string' ? m.content : JSON.stringify(m.content)) + 4, 0);

/**
 * Per-provider token budget, from the provider's rate-limit headers
 * (x-ratelimit-remaining-tokens / x-ratelimit-reset-tokens, as Groq sends
 * them). It is kept per server instance, which is enough to avoid sending a
 * request that is certain to be refused.
 */
const rateState = new Map();

/** "7.66s", "2m59.56s", "120ms", "1h2m" or plain seconds → milliseconds. */
function parseDuration(value) {
  const s = String(value ?? '').trim();
  if (!s) return null;
  if (/^\d+(\.\d+)?$/.test(s)) return Number(s) * 1000;
  let ms = 0;
  let matched = false;
  for (const [, n, unit] of s.matchAll(/(\d+(?:\.\d+)?)(ms|h|m|s)/g)) {
    matched = true;
    ms += Number(n) * { ms: 1, s: 1000, m: 60000, h: 3600000 }[unit];
  }
  return matched ? ms : null;
}

function recordRate(name, headers) {
  if (!headers || typeof headers.get !== 'function') return;
  const raw = headers.get('x-ratelimit-remaining-tokens');
  const remaining = Number(raw);
  if (raw === null || raw === undefined || !Number.isFinite(remaining)) return;
  const reset = parseDuration(headers.get('x-ratelimit-reset-tokens'));
  rateState.set(name, { remaining, resetAt: Date.now() + (reset ?? 60000) });
}

/** How long to wait before `need` tokens fit the provider's budget (0 = now). */
function waitFor(name, need) {
  const st = rateState.get(name);
  if (!st || st.remaining >= need) return 0;
  const wait = st.resetAt - Date.now();
  if (wait <= 0) { rateState.delete(name); return 0; }
  return wait + 250;
}

/** An AI failure with an HTTP status and a stable code for the client. */
const aiError = (message, status = 502, code = 'AI_ERROR') => Object.assign(new Error(message), { status, code });

const sleep = (ms) => new Promise((resolve) => { setTimeout(resolve, ms); });
const RETRYABLE = new Set([408, 425, 500, 502, 503, 504]);

/** User-facing messages for the two failures a user can act on. */
const TIMEOUT_MESSAGE = 'Request timed out, please try again.';
const TOO_LARGE_MESSAGE = 'Document too large. Please upload a shorter document or split it into parts.';
const timeoutError = () => aiError(TIMEOUT_MESSAGE, 504, 'AI_TIMEOUT');
const tooLargeError = () => aiError(TOO_LARGE_MESSAGE, 413, 'DOCUMENT_TOO_LARGE');

/**
 * POST JSON with a timeout, bounded retries on 5xx and timeouts, and an
 * overall deadline so a route always answers inside the function limit.
 * 429 is not retried here: the router decides whether to wait or to switch
 * provider.
 */
async function post(url, body, { auth, deadline = Date.now() + 55000, onHeaders } = {}) {
  let lastError;
  for (let attempt = 0; attempt <= retries(); attempt += 1) {
    const remaining = deadline - Date.now();
    if (remaining < 2000) break;
    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(), Math.min(timeoutMs(), remaining));
    try {
      const response = await fetch(url, {
        method: 'POST',
        signal: controller.signal,
        headers: { Authorization: `Bearer ${auth}`, 'Content-Type': 'application/json' },
        body: JSON.stringify(body),
      });
      if (onHeaders) onHeaders(response.headers);
      const data = await response.json().catch(() => null);
      if (response.ok) return data;
      const status = response.status;
      // Auth, quota and bad-request errors would fail the same way again: no retry.
      if (status === 401 || status === 403) throw Object.assign(aiError('The AI provider rejected the server\'s API key.', 502, 'AI_AUTH'), { fatal: true });
      if (status === 402) throw Object.assign(aiError('The AI provider\'s usage credits are exhausted.', 503, 'AI_QUOTA'), { fatal: true });
      // 413: the request is bigger than the provider accepts, so retrying cannot help.
      if (status === 413) throw Object.assign(tooLargeError(), { fatal: true });
      if (status === 429) {
        const header = response.headers.get('retry-after');
        const after = header === null || header === undefined || header === '' ? NaN : Number(header);
        throw Object.assign(aiError('The AI service is busy right now. Please try again in a minute.', 429, 'AI_RATE_LIMITED'),
          { fatal: true, retryAfterMs: Number.isFinite(after) && after >= 0 ? after * 1000 : null });
      }
      lastError = aiError(`The AI provider returned ${status}.`, status === 503 ? 503 : 502,
        status === 400 || status === 404 || status === 422 ? 'AI_BAD_REQUEST' : 'AI_ERROR');
      if (!RETRYABLE.has(status)) throw Object.assign(lastError, { fatal: true });
      await sleep(800 * (attempt + 1));
    } catch (error) {
      if (error.fatal) throw error;
      // Only our own typed errors pass through: a DOMException AbortError also
      // has a (numeric) `code`, which must not leak to the client untyped.
      if (typeof error.code === 'string' && error.status) lastError = error;
      else if (error.name === 'AbortError' || error.name === 'TimeoutError') lastError = timeoutError();
      else lastError = aiError('The AI provider could not be reached.', 503, 'AI_UNAVAILABLE');
    } finally {
      clearTimeout(timer);
    }
  }
  throw lastError || timeoutError();
}

/**
 * Plain typography: some models write narrow/no-break spaces (U+00A0,
 * U+2007, U+202F) and non-breaking hyphens (U+2010, U+2011). They break
 * matching against the source ("20 November 1985") and render as boxes in
 * PDF fonts, so they become an ordinary space and hyphen.
 */
const plainTypography = (text) => text.replace(/[   ]/g, ' ').replace(/[‐‑]/g, '-');
const stripThinking = (text) => plainTypography(String(text || '').replace(/<think>[\s\S]*?<\/think>/gi, '')).trim();

async function chatOnce(p, messages, { temperature, maxTokens, deadline }) {
  const model = p.model();
  const body = { model, messages, temperature, max_tokens: maxTokens };
  // gpt-oss is a reasoning model: reasoning tokens count against max_tokens and
  // the rate limit, and these tasks need little of it.
  if (p.name === 'groq' && /gpt-oss/.test(model)) body.reasoning_effort = 'low';
  const data = await post(`${p.base().replace(/\/+$/, '')}/chat/completions`, body,
    { auth: p.key(), deadline, onHeaders: (h) => recordRate(p.name, h) });
  const content = stripThinking(data?.choices?.[0]?.message?.content);
  if (!content) throw aiError('The AI returned an empty answer.', 502, 'AI_EMPTY');
  return { content, provider: p.name, model };
}

/** Errors after which the next provider is tried. */
const FALLBACK_CODES = new Set(['AI_RATE_LIMITED', 'DOCUMENT_TOO_LARGE', 'AI_TIMEOUT', 'AI_UNAVAILABLE',
  'AI_ERROR', 'AI_EMPTY', 'AI_QUOTA', 'AI_AUTH', 'AI_BAD_REQUEST']);

/**
 * Chat completion; returns the reply text. Requests are routed to the first
 * configured provider that accepts their size. On a rate limit, an oversized
 * request, a timeout or an outage, the next provider is tried. `options.meta`
 * (if given) receives the provider and model that answered.
 * `options.prefer` puts one provider first; `options.only` uses just one.
 */
async function chat(messages, { temperature = 0.2, maxTokens = 1800, deadline = Date.now() + 55000, meta, prefer, only } = {}) {
  if (!isConfigured()) throw aiError('AI processing is not enabled on this server.', 501, 'AI_NOT_CONFIGURED');
  const need = messagesTokens(messages) + maxTokens;
  let order = chatProviders();
  if (only) order = order.filter((p) => p.name === only);
  else if (prefer) order = [...order.filter((p) => p.name === prefer), ...order.filter((p) => p.name !== prefer)];
  order = order.filter((p) => need <= p.maxRequestTokens());
  if (!order.length) throw tooLargeError();
  let lastError;
  for (let i = 0; i < order.length; i += 1) {
    const p = order[i];
    const last = i === order.length - 1;
    for (let attempt = 0; attempt < 3; attempt += 1) {
      const left = deadline - Date.now();
      if (left < 5000) throw lastError || timeoutError();
      // Wait for the token budget to reset, unless another provider can answer now.
      let wait = waitFor(p.name, need);
      if (wait > 3000 && !last) break;
      if (wait > left - 8000) {
        lastError = lastError || aiError('The AI service is busy right now. Please try again in a minute.', 429, 'AI_RATE_LIMITED');
        break;
      }
      if (wait > 0) await sleep(wait);
      try {
        const result = await chatOnce(p, messages, { temperature, maxTokens, deadline });
        if (meta) Object.assign(meta, { provider: result.provider, model: result.model });
        return result.content;
      } catch (error) {
        lastError = error;
        if (!FALLBACK_CODES.has(error.code)) throw error;
        if (error.code !== 'AI_RATE_LIMITED' || !last) break;
        // Last provider and rate-limited: back off until its reset, then retry.
        wait = error.retryAfterMs ?? (waitFor(p.name, need) || 2000 * (attempt + 1));
        if (wait > deadline - Date.now() - 8000) break;
        await sleep(wait);
      }
    }
  }
  throw lastError || timeoutError();
}

/** Extracts the first JSON object from a model reply (handles code fences and prose). */
function parseJsonObject(content) {
  let text = stripThinking(content);
  const fence = text.match(/```(?:json)?\s*([\s\S]*?)```/i);
  if (fence) text = fence[1].trim();
  const start = text.indexOf('{');
  const end = text.lastIndexOf('}');
  if (start === -1 || end <= start) return null;
  try { return JSON.parse(text.slice(start, end + 1)); } catch (_) { return null; }
}

/**
 * Chat that must return a JSON object accepted by `validate(obj)`, which
 * returns a list of problems (empty = valid). One repair round-trip is made
 * with the problems quoted. A reply that is still invalid is an AI_INVALID
 * error, never a guessed result.
 */
async function chatJson(messages, validate, options = {}) {
  const deadline = options.deadline || Date.now() + 55000;
  const meta = options.meta || {};
  let content = await chat(messages, { ...options, deadline, meta });
  let parsed = parseJsonObject(content);
  let problems = parsed ? validate(parsed) : ['The reply was not a JSON object.'];
  if (!problems.length) return parsed;
  if (deadline - Date.now() < 6000) throw aiError('The AI returned a malformed result.', 502, 'AI_INVALID');
  content = await chat([...messages, { role: 'assistant', content: String(content).slice(0, 6000) },
    { role: 'user', content: `That reply is not valid: ${problems.slice(0, 5).join(' ')} Reply again with the corrected JSON object only.` }],
  { ...options, deadline, meta, prefer: meta.provider || options.prefer });
  parsed = parseJsonObject(content);
  problems = parsed ? validate(parsed) : ['The reply was not a JSON object.'];
  if (problems.length) throw aiError('The AI returned a malformed result.', 502, 'AI_INVALID');
  return parsed;
}

/** Text in an image (data URL), transcribed by Gemini's image input. */
async function vision(imageDataUrl, prompt, { maxTokens = 3000, deadline } = {}) {
  if (!hasVision()) throw aiError('AI text recognition is not enabled on this server.', 501, 'AI_NOT_CONFIGURED');
  const p = geminiProvider();
  const data = await post(`${p.base().replace(/\/+$/, '')}/chat/completions`, {
    model: visionModel(),
    temperature: 0,
    max_tokens: maxTokens,
    messages: [{ role: 'user', content: [
      { type: 'text', text: prompt },
      { type: 'image_url', image_url: { url: imageDataUrl } },
    ] }],
  }, { auth: p.key(), deadline: deadline || Date.now() + 55000, onHeaders: (h) => recordRate(p.name, h) });
  const content = stripThinking(data?.choices?.[0]?.message?.content);
  if (!content) throw aiError('The AI returned no text for this image.', 502, 'AI_EMPTY');
  return content;
}

/** Which models serve which capability (no secrets), for /ai/status and reports. */
const describe = () => {
  const list = chatProviders();
  return {
    provider: provider(),
    providers: list.map((p) => ({ name: p.name, model: p.model() })),
    chat_model: list[0]?.model() || null,
    fallback_model: list[1]?.model() || null,
    vision_model: visionModel(),
  };
};

module.exports = {
  isConfigured, hasVision, provider, describe, aiError, timeoutError, tooLargeError,
  TIMEOUT_MESSAGE, TOO_LARGE_MESSAGE,
  chat, chatJson, vision, parseJsonObject, estimateTokens, maxRequestTokens, providerByName, chatProviders,
  parseDuration, _rateState: rateState,
  chatModel, visionModel,
};
