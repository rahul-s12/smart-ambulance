import assert from 'node:assert/strict';
import test from 'node:test';
import { once } from 'node:events';
import { createApi } from '../src/server.js';
import { InMemoryTelemetryStore } from '../src/store.js';

test('API credentials separate gateway writes from dashboard reads, including stream', async (t) => {
  const { server } = createApi({ store: new InMemoryTelemetryStore(), gatewayApiToken: 'gateway-secret', dashboardApiToken: 'dashboard-secret' });
  server.listen(0);
  await once(server, 'listening');
  t.after(() => server.close());
  const base = `http://127.0.0.1:${server.address().port}`;
  const request = (path, token, method = 'GET') => fetch(`${base}${path}`, {
    method, headers: token ? { Authorization: `Bearer ${token}` } : {},
  });
  const location = '/api/ambulances/AMB-001/location';
  const start = '/api/ambulances/AMB-001/trip/start';
  assert.equal((await request('/health')).status, 200);
  assert.equal((await (await request('/health')).json()).apiAccess.enabled, true);
  for (const path of ['/api/ambulances', location, '/api/ambulances/AMB-001/observations', '/api/stream']) {
    assert.equal((await request(path)).status, 401);
    assert.equal((await request(path, 'wrong-secret')).status, 401);
  }
  assert.equal((await request(start, 'dashboard-secret', 'POST')).status, 401);
  assert.equal((await request(start, 'gateway-secret', 'POST')).status, 201);
  assert.equal((await request(location, 'gateway-secret')).status, 200);
  assert.equal((await request('/api/ambulances', 'gateway-secret')).status, 401);
  assert.equal((await request('/api/ambulances', 'dashboard-secret')).status, 200);
  assert.equal((await request(location, 'dashboard-secret')).status, 200);
  assert.equal((await request('/api/stream', 'gateway-secret')).status, 401);
  const stream = await request('/api/stream', 'dashboard-secret');
  assert.equal(stream.status, 200);
  await stream.body.cancel();
});

test('partial or identical access credentials fail closed', () => {
  const store = new InMemoryTelemetryStore();
  assert.throws(() => createApi({ store, gatewayApiToken: 'one' }), /distinct/);
  assert.throws(() => createApi({ store, dashboardApiToken: 'one' }), /distinct/);
  assert.throws(() => createApi({ store, gatewayApiToken: 'same', dashboardApiToken: 'same' }), /distinct/);
  const { server } = createApi({ store });
  server.close();
});
