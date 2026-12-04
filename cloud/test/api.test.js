import assert from 'node:assert/strict';
import test from 'node:test';
import { once } from 'node:events';
import { InMemoryTelemetryStore } from '../src/store.js';
import { createApi } from '../src/server.js';

test('cloud simulator endpoints no longer provide generated readings', async (t) => {
  const store = new InMemoryTelemetryStore();
  const { server } = createApi({ store });
  server.listen(0);
  await once(server, 'listening');
  t.after(() => server.close());
  const address = server.address();
  const base = `http://127.0.0.1:${address.port}`;
  const health = await (await fetch(`${base}/health`)).json();
  assert.equal(health.status, 'ok');
  assert.equal(health.storage, 'mongodb');
  const units = await (await fetch(`${base}/api/ambulances`)).json();
  assert.deepEqual(units.ambulances, []);
  assert.equal((await fetch(`${base}/api/ambulances/SIM-AMB-001/latest`)).status, 404);
  const rejected = await fetch(`${base}/api/telemetry`, { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: '{}' });
  assert.equal(rejected.status, 404);
});

test('API stores phone GPS updates and returns an OSRM ETA', async (t) => {
  const store = new InMemoryTelemetryStore();
  const routeService = {
    enabled: true,
    async route() {
      return { provider: 'osrm', distanceMeters: 4200, durationSeconds: 600, eta: '2026-11-03T10:10:00.000Z', routedAt: '2026-11-03T10:00:00.000Z' };
    },
  };
  const { server } = createApi({ store, routeService });
  server.listen(0);
  await once(server, 'listening');
  t.after(() => server.close());
  const address = server.address();
  const base = `http://127.0.0.1:${address.port}`;
  const body = {
    latitude: 12.9716,
    longitude: 77.5946,
    accuracyMeters: 8,
    speedMetersPerSecond: 4.2,
    capturedAt: '2026-11-03T10:00:00.000Z',
    destination: { hospitalName: 'City Hospital', latitude: 12.9352, longitude: 77.6245 },
  };
  const start = await fetch(`${base}/api/ambulances/AMB-001/trip/start`, { method: 'POST' });
  body.tripId = (await start.json()).trip.tripId;
  const created = await fetch(`${base}/api/ambulances/AMB-001/location`, { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(body) });
  assert.equal(created.status, 201);
  const result = await created.json();
  assert.equal(result.location.route.durationSeconds, 600);
  const latest = await (await fetch(`${base}/api/ambulances/AMB-001/location`)).json();
  assert.equal(latest.location.destination.hospitalName, 'City Hospital');
  assert.equal(latest.location.route.provider, 'osrm');
  const ended = await fetch(`${base}/api/ambulances/AMB-001/trip/end`, { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ tripId: body.tripId }) });
  assert.equal(ended.status, 200);
  const afterEnd = await (await fetch(`${base}/api/ambulances/AMB-001/location`)).json();
  assert.equal(afterEnd.trip.status, 'ended');
  assert.equal(afterEnd.location, null);
  const late = await fetch(`${base}/api/ambulances/AMB-001/location`, { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(body) });
  assert.equal(late.status, 409);
  const next = await (await fetch(`${base}/api/ambulances/AMB-001/trip/start`, { method: 'POST' })).json();
  assert.notEqual(next.trip.tripId, body.tripId);
  const nextLocation = await (await fetch(`${base}/api/ambulances/AMB-001/location`)).json();
  assert.equal(nextLocation.location, null);
  const oldEnd = await fetch(`${base}/api/ambulances/AMB-001/trip/end`, { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ tripId: body.tripId }) });
  assert.equal(oldEnd.status, 409);
});

test('API rejects incomplete GPS updates', async (t) => {
  const store = new InMemoryTelemetryStore();
  const { server } = createApi({ store });
  server.listen(0);
  await once(server, 'listening');
  t.after(() => server.close());
  const address = server.address();
  const response = await fetch(`http://127.0.0.1:${address.port}/api/ambulances/AMB-001/location`, { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: '{}' });
  assert.equal(response.status, 422);
  const body = await response.json();
  assert.match(body.errors.join(' '), /latitude.*destination/);
});

test('repeated and concurrent starts reuse the active trip; ending allows a new trip', async (t) => {
  const store = new InMemoryTelemetryStore();
  const { server } = createApi({ store });
  server.listen(0); await once(server, 'listening'); t.after(() => server.close());
  const base = `http://127.0.0.1:${server.address().port}/api/ambulances/AMB-001`;
  const starts = await Promise.all(Array.from({ length: 5 }, () => fetch(`${base}/trip/start`, { method: 'POST' })));
  const ids = await Promise.all(starts.map(async (response) => (await response.json()).trip.tripId));
  assert.equal(new Set(ids).size, 1);
  assert.equal(starts.filter((response) => response.status === 201).length, 1);
  assert.equal(starts.filter((response) => response.status === 200).length, 4);
  const end = await fetch(`${base}/trip/end`, { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ tripId: ids[0] }) });
  assert.equal(end.status, 200);
  const next = await fetch(`${base}/trip/start`, { method: 'POST' });
  assert.equal(next.status, 201);
  assert.notEqual((await next.json()).trip.tripId, ids[0]);
});

test('a hung routing service cannot prevent GPS storage', async (t) => {
  const store = new InMemoryTelemetryStore();
  const routeService = { enabled: true, route: () => new Promise(() => {}) };
  const { server } = createApi({ store, routeService, routeTimeoutMs: 30 });
  server.listen(0); await once(server, 'listening'); t.after(() => server.close());
  const base = `http://127.0.0.1:${server.address().port}/api/ambulances/AMB-001`;
  const started = await (await fetch(`${base}/trip/start`, { method: 'POST' })).json();
  const update = { tripId: started.trip.tripId, latitude: 13, longitude: 77, capturedAt: '2026-11-03T10:00:00.000Z', destination: { hospitalName: 'Demo', latitude: 13.1, longitude: 77.1 } };
  const response = await fetch(`${base}/location`, { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(update), signal: AbortSignal.timeout(1000) });
  assert.equal(response.status, 201);
  assert.equal((await response.json()).location.route, null);
  assert.equal((await store.latestLocation('AMB-001', started.trip.tripId)).latitude, 13);
});
