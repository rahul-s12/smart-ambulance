import assert from 'node:assert/strict';
import test from 'node:test';
import http from 'node:http';
import { once } from 'node:events';
import { createApi } from '../src/server.js';
import { StorageUnavailableError } from '../src/store.js';

const trip = { ambulanceId: 'A1', tripId: 't1', status: 'active' };
const observation = { readingId: 'r1', ambulanceId: 'A1', tripId: 't1', metric: 'heartRateBpm', value: 80, observedAt: '2026-01-01T00:00:00Z', source: { type: 'ble', simulated: true } };
const store = { tripState: async () => trip, deviceHistory: async () => [observation], latest: async () => { throw new Error('Retired history must not be used'); } };
async function listen(server, t) {
  server.listen(0, '127.0.0.1'); await once(server, 'listening');
  t.after(() => { server.closeAllConnections(); server.close(); });
  return `http://127.0.0.1:${server.address().port}`;
}
async function model(t, check = () => {}) {
  const server = http.createServer(async (req, res) => {
    let body = ''; for await (const part of req) body += part;
    const reading = JSON.parse(body); check(reading);
    res.writeHead(200, { 'Content-Type': 'application/json' });
    res.end(JSON.stringify({ readingId: reading.readingId, predictions: { heart_rate: { status: 'available', label: reading.metrics.heartRateBpm > 100 ? 'High' : 'Normal' } } }));
  });
  return listen(server, t);
}

test('prediction adapts latest per-metric simulated observations from the active trip only', async t => {
  const modelServiceUrl = await model(t, reading => {
    assert.equal(reading.source.type, 'simulation');
    assert.deepEqual(reading.metrics, { heartRateBpm: 80, spo2Percent: 98 });
  });
  const testStore = { ...store, deviceHistory: async (id, tripId, limit) => {
    assert.deepEqual([id, tripId, limit], ['A1', 't1', 100]);
    return [
      { ...observation, value: 65, readingId: 'old', observedAt: '2025-12-31T00:00:00Z' },
      { ...observation, tripId: 'previous', value: 120, readingId: 'other-trip' },
      { ...observation, ambulanceId: 'A2', value: 120, readingId: 'other-unit' },
      observation,
      { ...observation, metric: 'spo2Percent', value: 98, readingId: 'oxygen' },
    ];
  } };
  const { server } = createApi({ store: testStore, modelServiceUrl });
  const base = await listen(server, t);
  const data = await (await fetch(`${base}/api/ambulances/A1/prediction`)).json();
  assert.equal(data.status, 'available');
  assert.equal(data.tripId, 't1');
  assert.deepEqual(data.observationIds, { heartRateBpm: 'r1', spo2Percent: 'oxygen' });
  assert.equal(data.observedAtByMetric.heartRateBpm, observation.observedAt);
  assert.equal(data.predictions.heart_rate.label, 'Normal');
});

test('prediction accepts simulated app-demo observations', async t => {
  const modelServiceUrl = await model(t, reading => assert.equal(reading.metrics.heartRateBpm, 120));
  const testStore = { ...store, deviceHistory: async () => [{ ...observation, value: 120, source: { type: 'app-demo', simulated: true } }] };
  const { server } = createApi({ store: testStore, modelServiceUrl });
  const data = await (await fetch(`${await listen(server, t)}/api/ambulances/A1/prediction`)).json();
  assert.equal(data.status, 'available');
  assert.equal(data.predictions.heart_rate.label, 'High');
});

test('prediction refuses real observations without falling back to older simulated data', async t => {
  const { server } = createApi({ store });
  const base = await listen(server, t);
  assert.match((await (await fetch(`${base}/api/ambulances/A1/prediction`)).json()).reason, /not configured/);
  const other = createApi({ store: { ...store, deviceHistory: async () => [
    observation,
    { ...observation, observedAt: '2026-01-02T00:00:00Z', readingId: 'real', source: { type: 'ble', simulated: false } },
  ] }, modelServiceUrl: 'http://127.0.0.1:1' });
  const real = await (await fetch(`${await listen(other.server, t)}/api/ambulances/A1/prediction`)).json();
  assert.equal(real.status, 'unavailable');
  assert.match(real.reason, /disabled/);
  assert.equal(real.observationIds.heartRateBpm, 'real');
});

test('real sensor prediction requires opt-in and preserves source provenance', async t => {
  const real = { ...observation, source: { type: 'ble', simulated: false } };
  const modelServiceUrl = await model(t, reading => {
    assert.equal(reading.source.type, 'device');
    assert.deepEqual(reading.source.byMetric.heartRateBpm, real.source);
  });
  const testStore = { ...store, deviceHistory: async () => [real] };
  const { server } = createApi({ store: testStore, modelServiceUrl, experimentalRealSensorMl: true });
  const data = await (await fetch(`${await listen(server, t)}/api/ambulances/A1/prediction`)).json();
  assert.equal(data.status, 'available');
  assert.equal(data.inputType, 'real-sensor');
  assert.deepEqual(data.sourcesByMetric.heartRateBpm, real.source);
  assert.match(data.purpose, /not a clinical assessment/);
});

test('prediction waits when real and demo sources are mixed', async t => {
  const items = [
    { ...observation, source: { type: 'ble', simulated: false } },
    { ...observation, metric: 'spo2Percent', source: { type: 'app-demo', simulated: true } },
  ];
  const { server } = createApi({ store: { ...store, deviceHistory: async () => items }, modelServiceUrl: 'http://127.0.0.1:1', experimentalRealSensorMl: true });
  const data = await (await fetch(`${await listen(server, t)}/api/ambulances/A1/prediction`)).json();
  assert.equal(data.status, 'unavailable');
  assert.match(data.reason, /consistent source/);
});

test('prediction handles ended trips and durable storage failures', async t => {
  for (const [tripState, expected] of [
    [async () => ({ ...trip, status: 'ended' }), 200],
    [async () => { throw new StorageUnavailableError(); }, 503],
  ]) {
    const { server } = createApi({ store: { ...store, tripState } });
    const response = await fetch(`${await listen(server, t)}/api/ambulances/A1/prediction`);
    assert.equal(response.status, expected);
    if (expected === 200) assert.match((await response.json()).reason, /active trip/);
  }
});

test('prediction cannot return results after the active trip changes', async t => {
  let currentTrip = trip;
  const modelServiceUrl = await model(t, () => { currentTrip = { ...trip, status: 'ended' }; });
  const { server } = createApi({ store: { ...store, tripState: async () => currentTrip }, modelServiceUrl });
  const data = await (await fetch(`${await listen(server, t)}/api/ambulances/A1/prediction`)).json();
  assert.equal(data.status, 'unavailable');
  assert.match(data.reason, /Trip changed/);
});

test('prediction and synthetic example retain dashboard authorization and never store the example', async t => {
  const modelServiceUrl = await model(t, reading => {
    if (reading.ambulanceId === 'DEMO-EXAMPLE') assert.equal(reading.metrics.heartRateBpm, 120);
  });
  const { server } = createApi({ store: { ...store, save: async () => { throw new Error('Example must not be stored'); } }, modelServiceUrl, dashboardApiToken: 'dashboard', gatewayApiToken: 'gateway' });
  const base = await listen(server, t);
  for (const [path, method] of [['/api/ambulances/A1/prediction', 'GET'], ['/api/demo/alert-example', 'POST']]) {
    for (const token of ['', 'gateway']) assert.equal((await fetch(base + path, { method, headers: { Authorization: `Bearer ${token}` } })).status, 401);
    const response = await fetch(base + path, { method, headers: { Authorization: 'Bearer dashboard' } });
    assert.equal(response.status, 200);
    const data = await response.json();
    if (method === 'POST') {
      assert.equal(data.prediction.readingId, data.reading.readingId);
      assert.equal(data.prediction.predictions.heart_rate.label, 'High');
    }
  }
});
