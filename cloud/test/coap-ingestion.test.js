import assert from 'node:assert/strict';
import test from 'node:test';
import coap from 'coap';
import { createCoapIngestion } from '../src/coap-ingestion.js';
import { createObservationIngestion } from '../src/ingestion.js';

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

test('CoAP replay shares validation, deduplication and events with MQTT ingestion', async (t) => {
  const saved = new Map();
  const events = [];
  let online = true;
  const store = {
    async saveDeviceObservation(value) {
      if (!online) throw new Error('offline');
      const previous = saved.get(value.readingId);
      if (previous) return previous.fingerprint === value.fingerprint ? 'duplicate' : 'conflict';
      saved.set(value.readingId, value);
      return 'created';
    },
    async tripState(ambulanceId) { return { ambulanceId, tripId: 'trip-1', status: 'active' }; },
  };
  const ingest = createObservationIngestion({ store, onObservation: (event) => events.push(event) });
  const server = createCoapIngestion({ token: 'test-secret', ingest });
  await new Promise((resolve, reject) => server.listen(0, '127.0.0.1', (error) => error ? reject(error) : resolve()));
  t.after(() => server.close());
  const send = (observation) => new Promise((resolve, reject) => {
    const request = coap.request({ hostname: '127.0.0.1', port: server._sock.address().port, pathname: '/observations', method: 'POST', confirmable: true });
    request.on('response', (response) => { const parts = []; response.on('data', (part) => parts.push(part)); response.on('end', () => resolve({ code: response.code, body: JSON.parse(Buffer.concat(parts)) })); });
    request.on('error', reject);
    request.end(JSON.stringify({ token: 'test-secret', observation }));
  });
  const reading = { schemaVersion: 1, readingId: 'r1', ambulanceId: 'AMB-1', tripId: 'trip-1', deviceId: 'ESP-1', observedAt: '2026-11-20T12:00:00.000Z', metric: 'heartRateBpm', value: 78, unit: 'bpm', source: { type: 'ble', simulated: true } };
  assert.equal((await ingest(reading)).status, 201);
  const replay = await send(reading);
  assert.equal(replay.code, '2.04');
  assert.equal(replay.body.duplicate, true);
  assert.equal(replay.body.durable, true);
  assert.equal(events.length, 1);
  assert.equal((await send({ ...reading, value: 79 })).code, '4.09');
  assert.equal((await send({ ...reading, readingId: 'bad-unit', unit: 'celsius' })).code, '4.00');
  online = false;
  const failed = await send({ ...reading, readingId: 'offline' });
  assert.equal(failed.code, '5.03');
  assert.notEqual(failed.body.durable, true);
  assert.equal(saved.has('offline'), false);
});
