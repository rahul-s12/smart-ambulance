import assert from 'node:assert/strict';
import test from 'node:test';
import coap from 'coap';
import { createCoapIngestion } from '../src/coap-ingestion.js';

test('CoAP confirms only durable ingestion and retains reading identity', async (t) => {
  const seen = new Map();
  let releaseStorage;
  const storageGate = new Promise((resolve) => { releaseStorage = resolve; });
  const server = createCoapIngestion({ token: 'test-secret', ingest: async (observation) => {
    if (observation.readingId === 'gated') await storageGate;
    if (observation.readingId === 'offline') return { status: 503, body: { error: 'offline' } };
    const duplicate = seen.has(observation.readingId);
    seen.set(observation.readingId, observation);
    return { status: duplicate ? 200 : 201, body: { accepted: true, durable: true, readingId: observation.readingId, duplicate } };
  } });
  await new Promise((resolve, reject) => server.listen(0, '127.0.0.1', (error) => error ? reject(error) : resolve()));
  t.after(() => server.close());
  const port = server._sock.address().port;
  const send = (observation, token = 'test-secret') => new Promise((resolve, reject) => {
    const req = coap.request({ hostname: '127.0.0.1', port, pathname: '/observations', method: 'POST', confirmable: true });
    req.on('response', (res) => { const chunks = []; res.on('data', (chunk) => chunks.push(chunk)); res.on('end', () => resolve({ code: res.code, body: JSON.parse(Buffer.concat(chunks)) })); });
    req.on('error', reject); req.end(JSON.stringify({ token, observation }));
  });
  assert.equal((await send({ readingId: 'r1' }, 'wrong')).code, '4.01');
  let completed = false;
  const gated = send({ readingId: 'gated' }).then((result) => { completed = true; return result; });
  await new Promise((resolve) => setTimeout(resolve, 40));
  assert.equal(completed, false);
  releaseStorage();
  assert.equal((await gated).body.durable, true);
  const first = await send({ readingId: 'r1' });
  assert.equal(first.code, '2.01'); assert.equal(first.body.durable, true);
  const duplicate = await send({ readingId: 'r1' });
  assert.equal(duplicate.code, '2.04'); assert.equal(duplicate.body.duplicate, true);
  const unavailable = await send({ readingId: 'offline' });
  assert.equal(unavailable.code, '5.03'); assert.notEqual(unavailable.body.durable, true);
});
