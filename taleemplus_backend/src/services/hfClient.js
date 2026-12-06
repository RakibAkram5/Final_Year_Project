/**
 * The one AI provider layer for TaleemPlus (server-side only).
 *
 * Every AI feature — notes summarization, OCR of images/scans, exam question
 * generation and semantic answer grading — calls the functions here; no other
 * module talks to an AI API. The token never leaves the backend: the Flutter
 * app calls TaleemPlus routes, which call the provider from here.
 *
 * When no token is set `isConfigured()` is false, the routes answer
 * 501 AI_NOT_CONFIGURED and the app shows a clearly labelled offline result.
 * Nothing is ever invented on failure: errors carry a status and a code.
 *
 * Configuration (backend environment only):
 *   HF_API_TOKEN            Hugging Face fine-grained token with "Inference Providers" permission
 *   HF_BASE_URL             default https://router.huggingface.co
 *   HF_CHAT_MODEL           default Qwen/Qwen3-30B-A3B-Instruct-2507   (Apache-2.0, 262k context)
 *   HF_CHAT_FALLBACK_MODEL  default meta-llama/Llama-3.1-8B-Instruct   (used if the primary fails)
 *   HF_VISION_MODEL         default Qwen/Qwen3-VL-30B-A3B-Instruct     (Apache-2.0, OCR of images/scans)
 *   HF_EMBED_MODEL          default sentence-transformers/paraphrase-multilingual-MiniLM-L12-v2
 *   HF_TIMEOUT_MS           per request, default 45000 (routes also pass an overall deadline < 60 s)
 *   HF_RETRIES              retries on 429/5xx/timeouts, default 1
 *   AI_API_KEY + AI_BASE_URL + AI_MODEL
 *                           optional OpenAI-compatible gateway for chat instead of Hugging Face
 *                           (embeddings and vision still use Hugging Face).
 */

const env = (name, fallback = '') => (process.env[name] || '').trim() || fallback;
const hfToken = () => env('HF_API_TOKEN');
const gatewayKey = () => env('AI_API_KEY') || env('AI_GATEWAY_API_KEY');
const hfBase = () => env('HF_BASE_URL', 'https://router.huggingface.co').replace(/\/+$/, '');

const chatModel = () => (gatewayKey() ? env('AI_MODEL', 'anthropic/claude-sonnet-5-5') : env('HF_CHAT_MODEL', 'Qwen/Qwen3-30B-A3B-Instruct-2507'));
const fallbackChatModel = () => (gatewayKey() ? '' : env('HF_CHAT_FALLBACK_MODEL', 'meta-llama/Llama-3.1-8B-Instruct'));
const visionModel = () => env('HF_VISION_MODEL', 'Qwen/Qwen3-VL-30B-A3B-Instruct');
const embedModel = () => env('HF_EMBED_MODEL', 'sentence-transformers/paraphrase-multilingual-MiniLM-L12-v2');
const timeoutMs = () => Number(env('HF_TIMEOUT_MS', '45000'));
const retries = () => Math.max(0, Number(env('HF_RETRIES', '1')));

/** Chat (summaries, questions, grading) is available. */
const isConfigured = () => Boolean(hfToken() || gatewayKey());
/** Embeddings and vision need Hugging Face itself. */
const hasHuggingFace = () => Boolean(hfToken());
const provider = () => (gatewayKey() ? 'gateway' : (hfToken() ? 'huggingface' : null));

/** An AI failure with an HTTP status and a stable code for the client. */
const aiError = (message, status = 502, code = 'AI_ERROR') => Object.assign(new Error(message), { status, code });

const sleep = (ms) => new Promise((resolve) => { setTimeout(resolve, ms); });
const RETRYABLE = new Set([408, 425, 429, 500, 502, 503, 504]);

/** User-facing messages for the two failures a user can act on. */
const TIMEOUT_MESSAGE = 'Request timed out, please try again.';
const TOO_LARGE_MESSAGE = 'Document too large. Please upload a shorter document or split it into parts.';
const timeoutError = () => aiError(TIMEOUT_MESSAGE, 504, 'AI_TIMEOUT');
const tooLargeError = () => aiError(TOO_LARGE_MESSAGE, 413, 'DOCUMENT_TOO_LARGE');

/**
 * POST JSON with a timeout, bounded retries (429/5xx/timeouts, honouring
 * Retry-After up to 4 s) and an overall deadline so a route always answers
 * inside the function limit.
 */
async function post(url, body, { auth, deadline = Date.now() + 55000 } = {}) {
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
      const data = await response.json().catch(() => null);
      if (response.ok) return data;
      const status = response.status;
      // Auth, quota and bad-request errors would fail the same way again: no retry.
      if (status === 401 || status === 403) throw Object.assign(aiError('The AI provider rejected the server\'s API token.', 502, 'AI_AUTH'), { fatal: true });
      if (status === 402) throw Object.assign(aiError('The AI provider\'s usage credits are exhausted.', 503, 'AI_QUOTA'), { fatal: true });
      // 413: the request is bigger than the provider accepts — retrying cannot help.
      if (status === 413) throw Object.assign(tooLargeError(), { fatal: true });
      lastError = status === 429
        ? aiError('The AI provider is rate-limiting requests. Please try again in a minute.', 429, 'AI_RATE_LIMITED')
        : aiError(`The AI provider returned ${status}.`, status === 503 ? 503 : 502, status === 400 || status === 404 || status === 422 ? 'AI_BAD_REQUEST' : 'AI_ERROR');
      if (!RETRYABLE.has(status)) throw Object.assign(lastError, { fatal: true });
      const after = Number(response.headers.get('retry-after'));
      await sleep(Math.min(4000, Number.isFinite(after) && after > 0 ? after * 1000 : 800 * (attempt + 1)));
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

const stripThinking = (text) => String(text || '').replace(/<think>[\s\S]*?<\/think>/gi, '').trim();

async function chatOnce(model, messages, { temperature, maxTokens, deadline }) {
  const gateway = gatewayKey();
  const url = gateway ? `${env('AI_BASE_URL', 'https://ai-gateway.vercel.sh/v1').replace(/\/+$/, '')}/chat/completions`
    : `${hfBase()}/v1/chat/completions`;
  const data = await post(url, { model, messages, temperature, max_tokens: maxTokens },
    { auth: gateway || hfToken(), deadline });
  const content = stripThinking(data?.choices?.[0]?.message?.content);
  if (!content) throw aiError('The AI returned an empty answer.', 502, 'AI_EMPTY');
  return content;
}

/**
 * Chat completion; returns the reply text. Falls back to the secondary model
 * when the primary is unavailable (not on auth/quota errors, which would fail
 * the same way).
 */
async function chat(messages, { temperature = 0.2, maxTokens = 1800, model, deadline = Date.now() + 55000 } = {}) {
  if (!isConfigured()) throw aiError('AI processing is not enabled on this server.', 501, 'AI_NOT_CONFIGURED');
  const primary = model || chatModel();
  try {
    return await chatOnce(primary, messages, { temperature, maxTokens, deadline });
  } catch (error) {
    const backup = model ? '' : fallbackChatModel();
    if (!backup || ['AI_AUTH', 'AI_QUOTA', 'AI_RATE_LIMITED', 'DOCUMENT_TOO_LARGE'].includes(error.code) || deadline - Date.now() < 5000) throw error;
    return chatOnce(backup, messages, { temperature, maxTokens, deadline });
  }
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
 * with the problems quoted; a reply that is still invalid is an AI_INVALID
 * error, never a guessed result.
 */
async function chatJson(messages, validate, options = {}) {
  const deadline = options.deadline || Date.now() + 55000;
  let content = await chat(messages, { ...options, deadline });
  let parsed = parseJsonObject(content);
  let problems = parsed ? validate(parsed) : ['The reply was not a JSON object.'];
  if (!problems.length) return parsed;
  if (deadline - Date.now() < 6000) throw aiError('The AI returned a malformed result.', 502, 'AI_INVALID');
  content = await chat([...messages, { role: 'assistant', content: String(content).slice(0, 6000) },
    { role: 'user', content: `That reply is not valid: ${problems.slice(0, 5).join(' ')} Reply again with the corrected JSON object only.` }],
  { ...options, deadline });
  parsed = parseJsonObject(content);
  problems = parsed ? validate(parsed) : ['The reply was not a JSON object.'];
  if (problems.length) throw aiError('The AI returned a malformed result.', 502, 'AI_INVALID');
  return parsed;
}

/** Text in an image (data URL), transcribed by the vision model. */
async function vision(imageDataUrl, prompt, { maxTokens = 3000, deadline } = {}) {
  if (!hasHuggingFace()) throw aiError('AI text recognition is not enabled on this server.', 501, 'AI_NOT_CONFIGURED');
  const data = await post(`${hfBase()}/v1/chat/completions`, {
    model: visionModel(),
    temperature: 0,
    max_tokens: maxTokens,
    messages: [{ role: 'user', content: [
      { type: 'image_url', image_url: { url: imageDataUrl } },
      { type: 'text', text: prompt },
    ] }],
  }, { auth: hfToken(), deadline: deadline || Date.now() + 55000 });
  const content = stripThinking(data?.choices?.[0]?.message?.content);
  if (!content) throw aiError('The AI returned no text for this image.', 502, 'AI_EMPTY');
  return content;
}

/** Cosine similarities between `source` and each of `sentences` (sentence-similarity pipeline). */
async function similarity(source, sentences, { deadline } = {}) {
  if (!hasHuggingFace()) throw aiError('Semantic similarity is not enabled on this server.', 501, 'AI_NOT_CONFIGURED');
  const data = await post(`${hfBase()}/hf-inference/models/${embedModel()}`, {
    inputs: { source_sentence: source, sentences },
  }, { auth: hfToken(), deadline: deadline || Date.now() + 55000 });
  if (!Array.isArray(data) || data.length !== sentences.length || data.some((v) => typeof v !== 'number')) {
    throw aiError('The AI returned an unexpected similarity result.', 502, 'AI_INVALID');
  }
  return data.map((v) => Math.max(0, Math.min(1, v)));
}

/** Which models serve which capability (no secrets) — for /ai/status and reports. */
const describe = () => ({
  provider: provider(),
  chat_model: isConfigured() ? chatModel() : null,
  fallback_model: isConfigured() ? (fallbackChatModel() || null) : null,
  vision_model: hasHuggingFace() ? visionModel() : null,
  embedding_model: hasHuggingFace() ? embedModel() : null,
});

module.exports = {
  isConfigured, hasHuggingFace, provider, describe, aiError, timeoutError, tooLargeError,
  TIMEOUT_MESSAGE, TOO_LARGE_MESSAGE,
  chat, chatJson, vision, similarity, parseJsonObject,
  chatModel, visionModel, embedModel,
};
