import assert from 'node:assert/strict';
import test from 'node:test';
import http from 'node:http';
import { once } from 'node:events';
import { createDashboardServer } from '../server.js';

test('dashboard proxies reads and live stream with its own credential only', async (t) => {
  const received = [];
  const cloud = http.createServer((req, res) => {
    received.push({ path: req.url, authorization: req.headers.authorization });
    if (req.headers.authorization !== 'Bearer server-secret') {
      res.writeHead(401); return res.end();
    }
    if (req.url === '/api/stream') {
      res.writeHead(200, { 'Content-Type': 'text/event-stream' });
      res.write('event: trip\ndata: {}\n\n');
      return;
    }
    res.writeHead(200, { 'Content-Type': 'application/json' });
    res.end('{}');
  });
  cloud.listen(0, '127.0.0.1'); await once(cloud, 'listening');
  const dashboard = createDashboardServer({ apiOrigin: `http://127.0.0.1:${cloud.address().port}`, dashboardToken: 'server-secret' });
  dashboard.listen(0, '127.0.0.1'); await once(dashboard, 'listening');
  t.after(() => { dashboard.closeAllConnections(); dashboard.close(); cloud.closeAllConnections(); cloud.close(); });
  const base = `http://127.0.0.1:${dashboard.address().port}`;
  const response = await fetch(`${base}/api/ambulances`, { headers: { Authorization: 'Bearer client-supplied' } });
  assert.equal(response.status, 200);
  assert.equal(response.headers.get('authorization'), null);
  assert.equal((await response.text()).includes('server-secret'), false);
  assert.equal((await fetch(`${base}/api/ambulances/AMB/prediction`)).status, 200);
  const stream = await fetch(`${base}/api/stream`);
  assert.equal(stream.status, 200);
  const reader = stream.body.getReader();
  assert.match(new TextDecoder().decode((await reader.read()).value), /event: trip/);
  await reader.cancel();
  assert.deepEqual(received, [
    { path: '/api/ambulances', authorization: 'Bearer server-secret' },
    { path: '/api/ambulances/AMB/prediction', authorization: 'Bearer server-secret' },
    { path: '/api/stream', authorization: 'Bearer server-secret' },
  ]);
  assert.equal((await fetch(`${base}/api/ambulances/AMB/trip/start`, { method: 'POST' })).status, 405);
  assert.equal((await fetch(`${base}/api/unknown`)).status, 404);
  assert.equal((await fetch(`${base}/.env`)).status, 404);
  assert.equal(received.length, 3);
});

test('dashboard refuses API origins with credentials or paths', () => {
  assert.throws(() => createDashboardServer({ apiOrigin: 'http://user:pass@example.com' }));
  assert.throws(() => createDashboardServer({ apiOrigin: 'http://example.com/path' }));
});
