describe('internal ML service client', () => {
  const originalFetch = global.fetch;
  afterEach(() => {
    global.fetch = originalFetch;
    delete process.env.ML_SERVICE_URL;
    delete process.env.ML_INTERNAL_TOKEN;
    jest.resetModules();
  });

  it('uses the internal credential and the authenticated academy scope', async () => {
    process.env.ML_SERVICE_URL = 'http://127.0.0.1:8100';
    process.env.ML_INTERNAL_TOKEN = 'test-only-token';
    global.fetch = jest.fn().mockResolvedValue({ ok: true, json: async () => ({ status: 'INSUFFICIENT_DATA' }) });
    const client = require('../src/services/mlServiceClient');
    const response = await client.request('/models/status', { academyId: 'academy-test' });
    expect(response.status).toBe('INSUFFICIENT_DATA');
    const [url, options] = global.fetch.mock.calls[0];
    expect(url.toString()).toContain('academy_id=academy-test');
    expect(options.headers.Authorization).toBe('Bearer test-only-token');
  });

  it('honours a per-call budget: retries 0 means one attempt, no backoff', async () => {
    process.env.ML_SERVICE_URL = 'http://127.0.0.1:8100';
    process.env.ML_INTERNAL_TOKEN = 'test-only-token';
    process.env.ML_RETRY_BACKOFF_MS = '5000';
    global.fetch = jest.fn().mockResolvedValue({ ok: false, status: 503, json: async () => ({ detail: 'cold' }) });
    const client = require('../src/services/mlServiceClient');
    const started = Date.now();
    await expect(client.request('/models/status', { academyId: 'a', timeoutMs: 50, retries: 0 }))
      .rejects.toMatchObject({ status: 503 });
    expect(global.fetch).toHaveBeenCalledTimes(1);
    expect(Date.now() - started).toBeLessThan(1000);
    delete process.env.ML_RETRY_BACKOFF_MS;
  });

  it('fails closed when internal service configuration is missing', async () => {
    const client = require('../src/services/mlServiceClient');
    await expect(client.request('/models/status', { academyId: 'academy-test' }))
      .rejects.toMatchObject({ status: 503 });
  });
});
