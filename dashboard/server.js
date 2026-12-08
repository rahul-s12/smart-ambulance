import http from 'node:http';
import https from 'node:https';
import { readFile } from 'node:fs/promises';
import { extname, join } from 'node:path';
import { pathToFileURL } from 'node:url';

const types = { '.css': 'text/css; charset=utf-8', '.js': 'text/javascript; charset=utf-8', '.html': 'text/html; charset=utf-8' };
const publicFiles = new Set(['/index.html', '/app.js', '/styles.css']);

export function createDashboardServer({ apiOrigin = 'http://localhost:3000', dashboardToken = '', root = process.cwd() } = {}) {
  const origin = new URL(apiOrigin);
  if (!['http:', 'https:'].includes(origin.protocol) || origin.username || origin.password || origin.pathname !== '/' || origin.search || origin.hash) {
    throw new Error('API_ORIGIN must be an HTTP(S) origin without credentials or a path.');
  }
  const transport = origin.protocol === 'https:' ? https : http;
  const proxy = (request, response) => {
    // Only the dashboard's read-only API is proxied. Never forward a browser's
    // Authorization header or attach the server credential to write requests.
    const headers = { accept: request.headers.accept ?? '*/*' };
    if (dashboardToken) headers.authorization = `Bearer ${dashboardToken}`;
    const upstream = transport.request(new URL(request.url, origin), { method: 'GET', headers }, (upstreamResponse) => {
      response.writeHead(upstreamResponse.statusCode ?? 502, upstreamResponse.headers);
      upstreamResponse.pipe(response);
    });
    response.on('close', () => { if (!response.writableEnded) upstream.destroy(); });
    upstream.on('error', () => {
      if (response.headersSent || response.destroyed) return response.destroy();
      response.writeHead(502, { 'Content-Type': 'application/json; charset=utf-8' });
      response.end(JSON.stringify({ error: 'Cloud backend is unavailable. Start it from the cloud folder.' }));
    });
    upstream.end();
  };

  return http.createServer(async (request, response) => {
    const url = new URL(request.url, 'http://localhost');
    if (request.method !== 'GET') { response.writeHead(405, { Allow: 'GET' }); return response.end(); }
    const isReadApi = url.pathname === '/health' || url.pathname === '/api/ambulances' || url.pathname === '/api/stream' || /^\/api\/ambulances\/[^/]+\/(location|observations|prediction)$/.test(url.pathname);
    if (isReadApi) return proxy(request, response);
    const requested = url.pathname === '/' ? '/index.html' : url.pathname;
    if (!publicFiles.has(requested)) { response.writeHead(404); return response.end('Not found'); }
    try {
      const content = await readFile(join(root, requested.slice(1)));
      response.writeHead(200, { 'Content-Type': types[extname(requested)], 'Cache-Control': 'no-store' });
      response.end(content);
    } catch {
      response.writeHead(404, { 'Content-Type': 'text/plain; charset=utf-8' });
      response.end('Not found');
    }
  });
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  const port = Number(process.env.PORT ?? 5173);
  createDashboardServer({ apiOrigin: process.env.API_ORIGIN, dashboardToken: process.env.DASHBOARD_API_TOKEN }).listen(port, '127.0.0.1', () => console.log(`Hospital dashboard ready at http://localhost:${port}`));
}
