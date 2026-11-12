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
    async saveDeviceObservation(item) {
      const old = records.get(item.readingId);
      if (old) return old.fingerprint === item.fingerprint ? 'duplicate' : 'conflict';
      records.set(item.readingId, item); return 'created';
    },
  };
  const store = new ResilientTelemetryStore({ primary, fallback: new InMemoryTelemetryStore() });
  await store.connect();
  const simulator = { active: false, ambulanceId: 'SIM', intervalMs: 1000 };
  const { server } = createApi({ store, simulator, telemetryToken: 'secret' });
  server.listen(0); await once(server, 'listening'); t.after(() => server.close());
  const url = `http://127.0.0.1:${server.address().port}/api/device-observations`;
  const post = (body, token = 'secret') => fetch(url, { method: 'POST', headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${token}` }, body: JSON.stringify(body) });
  assert.equal((await post(observation, 'wrong')).status, 401);
  assert.equal((await post({ ...observation, unit: 'percent' })).status, 422);
  const first = await post(observation); assert.equal(first.status, 201);
  assert.deepEqual(await first.json(), { accepted: true, readingId: 'reading-1', duplicate: false, durable: true });
  const duplicate = await post(observation); assert.equal(duplicate.status, 200); assert.equal((await duplicate.json()).duplicate, true);
  assert.equal((await post({ ...observation, value: 79 })).status, 409);
  assert.equal(records.size, 1);
  assert.equal(records.get('reading-1').source.simulated, true);
  store.primaryAvailable = false;
  assert.equal((await post({ ...observation, readingId: 'reading-2' })).status, 503);
});
