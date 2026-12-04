import coap from 'coap';
import { createHash, timingSafeEqual } from 'node:crypto';

/// Plain UDP CoAP for isolated demonstration networks only. A shared token
/// provides a basic request check, but does not encrypt or authenticate replies.
export function createCoapIngestion({ token, ingest }) {
  if (!token) throw new Error('COAP_INGEST_TOKEN is required.');
  const digest = (value) => createHash('sha256').update(value).digest();
  const server = coap.createServer();
  server.on('request', async (request, response) => {
    const reply = (code, body) => { response.code = code; response.setOption('Content-Format', 'application/json'); response.end(JSON.stringify(body)); };
    if (request.method !== 'POST' || request.url !== '/observations') return reply('4.04', { error: 'Not found' });
    if (request.payload.length > 8192) return reply('4.13', { error: 'Request too large' });
    let message;
    try { message = JSON.parse(request.payload.toString('utf8')); }
    catch { return reply('4.00', { error: 'Invalid JSON' }); }
    const provided = typeof message?.token === 'string' ? message.token : '';
    if (!provided || !timingSafeEqual(digest(provided), digest(token))) return reply('4.01', { error: 'Unauthorized' });
    try {
      const result = await ingest(message.observation);
      const code = result.status === 201 ? '2.01' : result.status === 200 ? '2.04' : result.status === 409 ? '4.09' : result.status >= 500 ? '5.03' : '4.00';
      return reply(code, result.body);
    } catch {
      return reply('5.03', { error: 'Telemetry storage unavailable' });
    }
  });
  return server;
}
