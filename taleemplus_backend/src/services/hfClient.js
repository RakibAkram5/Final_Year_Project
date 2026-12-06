/**
 * Hugging Face Inference client (server-side only).
 *
 * The token never leaves the backend: the Flutter app calls TaleemPlus API
 * routes, which call Hugging Face here. When `HF_API_TOKEN` is not set every
 * caller sees `isConfigured() === false` and the app uses its offline
 * algorithms (TextRank, TF-IDF, curriculum bank) instead — no response is
 * ever invented.
 *
 *   HF_API_TOKEN     required to enable (a fine-grained "Inference" token)
 *   HF_BASE_URL      default https://router.huggingface.co
 *   HF_CHAT_MODEL    default Qwen/Qwen2.5-7B-Instruct (multilingual incl. Urdu)
 *   HF_EMBED_MODEL   default sentence-transformers/paraphrase-multilingual-MiniLM-L12-v2
 *   HF_TIMEOUT_MS    default 25000 (fits the 30 s function limit)
 */

const token = () => (process.env.HF_API_TOKEN || '').trim();
const baseUrl = () => (process.env.HF_BASE_URL || 'https://router.huggingface.co').replace(/\/+$/, '');
const chatModel = () => process.env.HF_CHAT_MODEL || 'Qwen/Qwen2.5-7B-Instruct';
const embedModel = () => process.env.HF_EMBED_MODEL || 'sentence-transformers/paraphrase-multilingual-MiniLM-L12-v2';
const timeoutMs = () => Number(process.env.HF_TIMEOUT_MS || 25000);

const isConfigured = () => Boolean(token());

const upstreamError = (message, status = 502) => Object.assign(new Error(message), { status });

async function post(url, body) {
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), timeoutMs());
  try {
    const response = await fetch(url, {
      method: 'POST',
      signal: controller.signal,
      headers: { Authorization: `Bearer ${token()}`, 'Content-Type': 'application/json' },
      body: JSON.stringify(body),
    });
    const data = await response.json().catch(() => null);
    if (!response.ok) {
      // 503 = model loading / provider busy; surface as retryable without leaking details.
      throw upstreamError(`Hugging Face returned ${response.status}.`, response.status === 503 ? 503 : 502);
    }
    return data;
  } catch (error) {
    if (error.status) throw error;
    throw upstreamError(error.name === 'AbortError' ? 'Hugging Face did not respond in time.' : 'Hugging Face request failed.');
  } finally {
    clearTimeout(timer);
  }
}

/** OpenAI-compatible chat completion through the HF router. Returns the text content. */
async function chat(messages, { temperature = 0.2, maxTokens = 1800, json = false } = {}) {
  const data = await post(`${baseUrl()}/v1/chat/completions`, {
    model: chatModel(),
    messages,
    temperature,
    max_tokens: maxTokens,
    ...(json ? { response_format: { type: 'json_object' } } : {}),
  });
  const content = data?.choices?.[0]?.message?.content;
  if (!content) throw upstreamError('Hugging Face returned an empty answer.');
  return String(content);
}

/** Cosine similarities between `source` and each of `sentences` (sentence-similarity pipeline). */
async function similarity(source, sentences) {
  const data = await post(`${baseUrl()}/hf-inference/models/${embedModel()}`, {
    inputs: { source_sentence: source, sentences },
  });
  if (!Array.isArray(data) || data.length !== sentences.length || data.some((v) => typeof v !== 'number')) {
    throw upstreamError('Hugging Face returned an unexpected similarity result.');
  }
  return data.map((v) => Math.max(0, Math.min(1, v)));
}

/** Extracts the first JSON object from a model reply (handles code fences and prose). */
function parseJsonObject(content) {
  let text = String(content || '').trim();
  const fence = text.match(/```(?:json)?\s*([\s\S]*?)```/i);
  if (fence) text = fence[1].trim();
  const start = text.indexOf('{');
  const end = text.lastIndexOf('}');
  if (start === -1 || end <= start) return null;
  try { return JSON.parse(text.slice(start, end + 1)); } catch (_) { return null; }
}

module.exports = { isConfigured, chat, similarity, parseJsonObject, chatModel, embedModel };
