import http from 'node:http';
import { EventEmitter } from 'node:events';
import { randomUUID, createHash, timingSafeEqual } from 'node:crypto';
import { createLocationRecord, validateLocationUpdate } from './location.js';
import { createRouteCache } from './routing.js';
import { createObservationIngestion } from './ingestion.js';
import { StorageUnavailableError } from './store.js';

const json = (response, status, body) => {
  response.writeHead(status, { 'Content-Type': 'application/json; charset=utf-8' });
  response.end(JSON.stringify(body));
};

const readJson = async (request) => {
  let body = '';
  for await (const chunk of request) body += chunk;
  return JSON.parse(body || '{}');
};

export function createApi({ store, routeService, routeTimeoutMs, telemetryToken, mqttStatus, gatewayApiToken, dashboardApiToken, modelServiceUrl = null, experimentalRealSensorMl = false }) {
  const accessEnabled = Boolean(gatewayApiToken || dashboardApiToken);
  if (accessEnabled && (!gatewayApiToken || !dashboardApiToken || gatewayApiToken === dashboardApiToken)) {
    throw new Error('Set distinct GATEWAY_API_TOKEN and DASHBOARD_API_TOKEN values, or leave both unset for local development.');
  }
  const digest = (value) => createHash('sha256').update(value).digest();
  const matchesToken = (provided, expected) => Boolean(provided && expected) && timingSafeEqual(digest(provided), digest(expected));
  const events = new EventEmitter();
  const routes = createRouteCache({ routeService: routeService ?? { enabled: false }, routeTimeoutMs });
  events.setMaxListeners(0);
  const ingestObservation = createObservationIngestion({ store, onObservation: (observation) => events.emit('deviceObservation', observation) });
  const predict = async (reading) => {
    const response = await fetch(new URL('/predict', modelServiceUrl), {
      method: 'POST', headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify(reading), signal: AbortSignal.timeout(3000),
    });
    if (!response.ok) throw new Error(`Model service returned ${response.status}`);
    const result = await response.json();
    if (result.readingId !== reading.readingId) throw new Error('Model service returned a different reading.');
    return result;
  };
  const server = http.createServer(async (request, response) => {
    const url = new URL(request.url, `http://${request.headers.host}`);
    response.setHeader('Access-Control-Allow-Origin', '*');
    response.setHeader('Access-Control-Allow-Methods', 'GET, POST, OPTIONS');
    response.setHeader('Access-Control-Allow-Headers', 'Content-Type, Authorization');
    try {
      if (request.method === 'OPTIONS') {
        response.writeHead(204);
        return response.end();
      }
      if (request.method === 'GET' && url.pathname === '/health') {
        return json(response, 200, { status: 'ok', storage: store.storage ?? 'mongodb', apiAccess: { enabled: accessEnabled }, mqtt: mqttStatus ? mqttStatus() : { configured: false, connected: false, subscribed: false } });
      }
      // The existing HTTP observation endpoint uses its separate ingestion token.
      if (accessEnabled && url.pathname.startsWith('/api/') && url.pathname !== '/api/device-observations') {
        const authorization = request.headers.authorization ?? '';
        const provided = authorization.startsWith('Bearer ') ? authorization.slice(7) : '';
        const isLocationRead = request.method === 'GET' && /^\/api\/ambulances\/[^/]+\/location$/.test(url.pathname);
        const isGatewayWrite = request.method === 'POST' && /^\/api\/ambulances\/[^/]+\/(location|trip\/(start|end))$/.test(url.pathname);
        const isDashboardRead = request.method === 'GET' && (url.pathname === '/api/ambulances' || url.pathname === '/api/stream' || /^\/api\/ambulances\/[^/]+\/(location|observations|prediction)$/.test(url.pathname));
        const isDemoPrediction = request.method === 'POST' && url.pathname === '/api/demo/alert-example';
        const allowed = ((isDashboardRead || isDemoPrediction) && matchesToken(provided, dashboardApiToken)) ||
          ((isGatewayWrite || isLocationRead) && matchesToken(provided, gatewayApiToken));
        if (!allowed) return json(response, 401, { error: 'Unauthorized' });
      }
      if (request.method === 'GET' && url.pathname === '/api/ambulances') return json(response, 200, { ambulances: await store.listAmbulances() });
      if (request.method === 'POST' && url.pathname === '/api/demo/alert-example') {
        if (!modelServiceUrl) return json(response, 503, { error: 'Model service is not configured.' });
        const reading = { schemaVersion: 1, readingId: randomUUID(), ambulanceId: 'DEMO-EXAMPLE', observedAt: new Date().toISOString(), metrics: { heartRateBpm: 120, spo2Percent: 97, temperatureC: 36.8 }, source: { type: 'simulation', label: 'Alert example' } };
        try { return json(response, 200, { reading, prediction: await predict(reading) }); }
        catch (error) { console.warn(`Example prediction unavailable: ${error.message}`); return json(response, 503, { error: 'Model service unavailable.' }); }
      }
      const predictionMatch = url.pathname.match(/^\/api\/ambulances\/([^/]+)\/prediction$/);
      if (request.method === 'GET' && predictionMatch) {
        const ambulanceId = decodeURIComponent(predictionMatch[1]);
        const trip = await store.tripState(ambulanceId);
        if (trip?.status !== 'active') return json(response, 200, { status: 'unavailable', reason: 'No active trip.' });
        const observations = await store.deviceHistory(ambulanceId, trip.tripId, 100);
        const metrics = {}, observationIds = {}, observedAtByMetric = {}, sourcesByMetric = {};
        const selected = [];
        const supported = ['heartRateBpm', 'spo2Percent', 'temperatureC'];
        for (const item of [...observations].sort((a, b) => Date.parse(b.observedAt) - Date.parse(a.observedAt) || String(b.readingId).localeCompare(String(a.readingId)))) {
          if (item.ambulanceId !== ambulanceId || item.tripId !== trip.tripId || !supported.includes(item.metric) || Object.hasOwn(metrics, item.metric)) continue;
          metrics[item.metric] = item.value;
          observationIds[item.metric] = item.readingId;
          observedAtByMetric[item.metric] = item.observedAt;
          sourcesByMetric[item.metric] = item.source;
          selected.push(item);
        }
        const metadata = { tripId: trip.tripId, observationIds, observedAtByMetric, sourcesByMetric };
        if (!selected.length) return json(response, 200, { status: 'unavailable', ...metadata, reason: 'No observations for the active trip.' });
        if (selected.some(item => !['ble', 'app-demo'].includes(item.source?.type) || typeof item.source?.simulated !== 'boolean' || (item.source.type === 'app-demo' && !item.source.simulated))) return json(response, 200, { status: 'unavailable', ...metadata, reason: 'Unsupported observation source.' });
        const containsReal = selected.some(item => item.source.simulated === false);
        const containsSimulated = selected.some(item => item.source.simulated === true);
        if (containsReal && containsSimulated) return json(response, 200, { status: 'unavailable', ...metadata, reason: 'Waiting for observations from a consistent source.' });
        if (containsReal && !experimentalRealSensorMl) return json(response, 200, { status: 'unavailable', ...metadata, reason: 'Experimental real-sensor predictions are disabled.' });
        if (!modelServiceUrl) return json(response, 200, { status: 'unavailable', ...metadata, reason: 'Model service is not configured.' });
        const reading = { schemaVersion: 1, readingId: createHash('sha256').update(JSON.stringify([trip.tripId, observationIds])).digest('hex'), ambulanceId, observedAt: selected[0].observedAt, metrics, source: { type: containsReal ? 'device' : 'simulation', label: containsReal ? 'Real sensor observations' : 'Simulated observations', byMetric: sourcesByMetric } };
        try {
          const result = await predict(reading);
          const currentTrip = await store.tripState(ambulanceId);
          if (currentTrip?.status !== 'active' || currentTrip.tripId !== trip.tripId) return json(response, 200, { status: 'unavailable', reason: 'Trip changed while predicting.' });
          return json(response, 200, { ...result, status: 'available', ...metadata, inputType: containsReal ? 'real-sensor' : 'simulated', purpose: 'Experimental research demonstration only; not a clinical assessment.' });
        } catch (error) {
          if (error instanceof StorageUnavailableError) throw error;
          console.warn(`Simulation model service unavailable: ${error.message}`);
          return json(response, 200, { status: 'unavailable', ...metadata, reason: 'Model service unavailable.' });
        }
      }
      const matches = url.pathname.match(/^\/api\/ambulances\/([^/]+)\/observations$/);
      if (request.method === 'GET' && matches) {
        const ambulanceId = decodeURIComponent(matches[1]);
        const trip = await store.tripState(ambulanceId);
        if (!trip || trip.status !== 'active') return json(response, 200, { trip, observations: [] });
        const requested = Number(url.searchParams.get('limit') ?? 30);
        const limit = Number.isSafeInteger(requested) ? Math.min(Math.max(requested, 1), 100) : 30;
        try { return json(response, 200, { trip, observations: await store.deviceHistory(ambulanceId, trip.tripId, limit) }); }
        catch { return json(response, 503, { error: 'Device observation storage unavailable.' }); }
      }
      const locationMatch = url.pathname.match(/^\/api\/ambulances\/([^/]+)\/location$/);
      const tripMatch = url.pathname.match(/^\/api\/ambulances\/([^/]+)\/trip\/(start|end)$/);
      if (request.method === 'POST' && tripMatch) {
        const ambulanceId = decodeURIComponent(tripMatch[1]).trim();
        if (!ambulanceId) return json(response, 422, { errors: ['ambulanceId is required.'] });
        if (tripMatch[2] === 'start') {
          const candidate = { ambulanceId, tripId: randomUUID(), status: 'active', startedAt: new Date().toISOString() };
          const trip = await store.startOrGetActiveTrip(candidate);
          const created = trip.tripId === candidate.tripId;
          if (created) events.emit('trip', trip);
          return json(response, created ? 201 : 200, { trip });
        }
        const body = await readJson(request);
        if (typeof body.tripId !== 'string' || !body.tripId) return json(response, 422, { errors: ['tripId is required.'] });
        const trip = await store.endTrip(ambulanceId, body.tripId, new Date().toISOString());
        if (!trip) return json(response, 409, { error: 'Trip is not active or does not match.' });
        events.emit('trip', trip);
        return json(response, 200, { trip });
      }
      if (request.method === 'GET' && locationMatch) {
        const ambulanceId = decodeURIComponent(locationMatch[1]);
        const trip = await store.tripState(ambulanceId);
        return json(response, 200, { trip, location: trip?.status === 'active' ? await store.latestLocation(ambulanceId, trip.tripId) : null });
      }
      if (request.method === 'GET' && url.pathname === '/api/stream') {
        response.writeHead(200, { 'Content-Type': 'text/event-stream', 'Cache-Control': 'no-cache', Connection: 'keep-alive' });
        response.write(': Smart Ambulance event stream\n\n');
        const onObservation = (observation) => response.write(`event: device-observation\ndata: ${JSON.stringify(observation)}\n\n`);
        const onLocation = (location) => response.write(`event: location\ndata: ${JSON.stringify(location)}\n\n`);
        const onTrip = (trip) => response.write(`event: trip\ndata: ${JSON.stringify(trip)}\n\n`);
        events.on('deviceObservation', onObservation);
        events.on('location', onLocation);
        events.on('trip', onTrip);
        request.on('close', () => {
          events.off('deviceObservation', onObservation);
          events.off('location', onLocation);
          events.off('trip', onTrip);
        });
        return;
      }
      if (request.method === 'POST' && url.pathname === '/api/device-observations') {
        if (!telemetryToken) return json(response, 503, { error: 'Device ingestion is not configured.' });
        const authorization = request.headers.authorization ?? '';
        const provided = authorization.startsWith('Bearer ') ? authorization.slice(7) : '';
        if (!matchesToken(provided, telemetryToken)) return json(response, 401, { error: 'Unauthorized' });
        const body = await readJson(request);
        const result = await ingestObservation(body);
        return json(response, result.status, result.body);
      }
      if (request.method === 'POST' && locationMatch) {
        const ambulanceId = decodeURIComponent(locationMatch[1]);
        if (!ambulanceId.trim()) return json(response, 422, { errors: ['ambulanceId is required.'] });
        const update = await readJson(request);
        const errors = validateLocationUpdate(update);
        if (typeof update.tripId !== 'string' || !update.tripId) errors.push('tripId is required.');
        if (errors.length) return json(response, 422, { errors });
        const trip = await store.tripState(ambulanceId);
        if (trip?.status !== 'active' || trip.tripId !== update.tripId) return json(response, 409, { error: 'Trip is not active or does not match.' });
        let route = null;
        try {
          route = await routes.routeFor(ambulanceId, update, update.destination);
        } catch (error) {
          console.warn(`Could not calculate OSRM route for ${ambulanceId}: ${error.message}`);
        }
        const location = createLocationRecord({ ambulanceId, update, route });
        location.tripId = update.tripId;
        await store.saveLocation(location);
        const currentTrip = await store.tripState(ambulanceId);
        if (currentTrip?.status === 'active' && currentTrip.tripId === update.tripId) events.emit('location', location);
        return json(response, 201, { accepted: true, location });
      }
      return json(response, 404, { error: 'Not found' });
    } catch (error) {
      if (error instanceof SyntaxError) return json(response, 400, { error: 'Body must be valid JSON' });
      if (error instanceof StorageUnavailableError) return json(response, 503, { error: 'Durable storage unavailable. Please retry.' });
      console.error(error);
      return json(response, 500, { error: 'Internal server error' });
    }
  });
  return { server, ingestObservation };
}
