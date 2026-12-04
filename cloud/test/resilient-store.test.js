import assert from 'node:assert/strict';
import test from 'node:test';
import { InMemoryTelemetryStore, ResilientTelemetryStore } from '../src/store.js';

test('resilient store keeps test telemetry available when MongoDB is down', async () => {
  const primary = { connect: async () => { throw new Error('TLS unavailable'); }, close: async () => {} };
  const store = new ResilientTelemetryStore({ primary, fallback: new InMemoryTelemetryStore(), onPrimaryError: () => {} });
  await store.connect();
  const reading = { ambulanceId: 'SIM-AMB-001', readingId: 'test-reading' };
  await store.save(reading);
  assert.equal(store.storage, 'memory-fallback');
  assert.equal((await store.latest('SIM-AMB-001')).readingId, reading.readingId);
});

test('outage rejects trip and location operations and reconnect does not replay stale state', async () => {
  const primary = new InMemoryTelemetryStore();
  const fallback = new InMemoryTelemetryStore();
  const store = new ResilientTelemetryStore({ primary, fallback, onPrimaryError: () => {} });
  const trip = { ambulanceId: 'AMB-1', tripId: 'one', status: 'active' };
  await store.connect();
  await store.startOrGetActiveTrip(trip);
  await fallback.startTrip({ ...trip, tripId: 'stale' });
  primary.saveLocation = async () => { throw new Error('disconnected'); };
  await assert.rejects(store.saveLocation({ ambulanceId: 'AMB-1' }), { name: 'StorageUnavailableError' });
  await assert.rejects(store.tripState('AMB-1'), { name: 'StorageUnavailableError' });
  await assert.rejects(store.startOrGetActiveTrip({ ...trip, tripId: 'two' }), { name: 'StorageUnavailableError' });
  await assert.rejects(store.endTrip('AMB-1', 'one', 'now'), { name: 'StorageUnavailableError' });
  assert.equal(fallback.locations.length, 0);
  await store.reconnect();
  assert.equal((await store.tripState('AMB-1')).tripId, 'one');
  assert.equal((await store.startOrGetActiveTrip({ ...trip, tripId: 'two' })).tripId, 'one');
  assert.equal((await store.endTrip('AMB-1', 'one', 'now')).status, 'ended');
});

test('a committed start whose response is lost is returned after reconnect', async () => {
  const primary = new InMemoryTelemetryStore();
  const start = primary.startOrGetActiveTrip.bind(primary);
  let fail = true;
  primary.startOrGetActiveTrip = async (trip) => {
    const result = await start(trip);
    if (fail) { fail = false; throw new Error('response lost'); }
    return result;
  };
  const store = new ResilientTelemetryStore({ primary, fallback: new InMemoryTelemetryStore(), onPrimaryError: () => {} });
  await store.connect();
  await assert.rejects(store.startOrGetActiveTrip({ ambulanceId: 'AMB-1', tripId: 'one', status: 'active' }), { name: 'StorageUnavailableError' });
  await store.reconnect();
  assert.equal((await store.startOrGetActiveTrip({ ambulanceId: 'AMB-1', tripId: 'two', status: 'active' })).tripId, 'one');
});

test('trip and location endpoints return 503 when storage is unavailable', async (t) => {
  const { createApi } = await import('../src/server.js');
  const store = new ResilientTelemetryStore({ primary: { async connect() { throw new Error('offline'); } }, fallback: new InMemoryTelemetryStore(), onPrimaryError: () => {} });
  await store.connect();
  const { server } = createApi({ store });
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
  t.after(() => new Promise((resolve) => server.close(resolve)));
  const base = `http://127.0.0.1:${server.address().port}/api/ambulances/AMB-1`;
  for (const [path, options] of [
    ['/trip/start', { method: 'POST' }],
    ['/trip/end', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ tripId: 'one' }) }],
    ['/location', {}],
  ]) assert.equal((await fetch(base + path, options)).status, 503, path);
});
