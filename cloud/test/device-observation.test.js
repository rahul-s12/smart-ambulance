import assert from 'node:assert/strict';
import test from 'node:test';
import { once } from 'node:events';
import { createApi } from '../src/server.js';
import { ResilientTelemetryStore, InMemoryTelemetryStore } from '../src/store.js';

const observation = {
  schemaVersion: 1, readingId: 'reading-1', ambulanceId: 'AMB-001', tripId: 'trip-1',
  deviceId: 'device-1', observedAt: '2026-11-12T10:00:00.000Z',
  metric: 'heartRateBpm', value: 78, unit: 'bpm', source: { type: 'ble', simulated: true },
};

test('device ingestion authenticates, validates, and acknowledges durable idempotent writes', async (t) => {
  const records = new Map();
  const primary = {
    async connect() {},
    async tripState(ambulanceId) { return { ambulanceId, tripId: 'trip-1', status: 'active' }; },
    async deviceHistory(ambulanceId, tripId, limit) {
      return [...records.values()].filter((item) => item.ambulanceId === ambulanceId && item.tripId === tripId).slice(0, limit).map(({ fingerprint, ...item }) => item);
    },
    async saveDeviceObservation(item) {
      const old = records.get(item.readingId);
      if (old) return old.fingerprint === item.fingerprint ? 'duplicate' : 'conflict';
      records.set(item.readingId, item); return 'created';
    },
  };
  const store = new ResilientTelemetryStore({ primary, fallback: new InMemoryTelemetryStore() });
  await store.connect();
  const { server } = createApi({ store, telemetryToken: 'secret' });
  server.listen(0); await once(server, 'listening'); t.after(() => server.close());
  const url = `http://127.0.0.1:${server.address().port}/api/device-observations`;
  const post = (body, token = 'secret') => fetch(url, { method: 'POST', headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${token}` }, body: JSON.stringify(body) });
  assert.equal((await post(observation, 'wrong')).status, 401);
  assert.equal((await post({ ...observation, unit: 'percent' })).status, 422);
  const streamAbort = new AbortController();
  const stream = await fetch(`http://127.0.0.1:${server.address().port}/api/stream`, { signal: streamAbort.signal });
  const reader = stream.body.getReader();
  await reader.read();
  const first = await post(observation); assert.equal(first.status, 201);
  assert.deepEqual(await first.json(), { accepted: true, readingId: 'reading-1', duplicate: false, durable: true });
  const event = new TextDecoder().decode((await reader.read()).value);
  assert.match(event, /event: device-observation/);
  assert.match(event, /"simulated":true/);
  streamAbort.abort();
  const history = await (await fetch(`http://127.0.0.1:${server.address().port}/api/ambulances/AMB-001/observations`)).json();
  assert.equal(history.observations.length, 1);
  assert.equal(history.observations[0].readingId, 'reading-1');
  assert.equal(history.observations[0].fingerprint, undefined);
  const duplicate = await post(observation); assert.equal(duplicate.status, 200); assert.equal((await duplicate.json()).duplicate, true);
  assert.equal((await post({ ...observation, value: 79 })).status, 409);
  assert.equal(records.size, 1);
  assert.equal(records.get('reading-1').source.simulated, true);
  store.primaryAvailable = false;
  assert.equal((await post({ ...observation, readingId: 'reading-2' })).status, 503);
});

test('app demo source stays identifiable and cannot claim real observations', async () => {
  const { validateDeviceObservation, normalizeDeviceObservation } = await import('../src/device-observation.js');
  const example = { ...observation, readingId: 'demo-1', source: { type: 'app-demo', simulated: true } };
  assert.deepEqual(validateDeviceObservation(example), []);
  assert.deepEqual(normalizeDeviceObservation(example).source, { type: 'app-demo', simulated: true });
  assert.ok(validateDeviceObservation({ ...example, source: { type: 'app-demo', simulated: false } }).length > 0);
});
