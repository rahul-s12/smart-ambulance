import http from 'node:http';
import { EventEmitter } from 'node:events';
import { randomUUID, createHash, timingSafeEqual } from 'node:crypto';
import { createLocationRecord, validateLocationUpdate } from './location.js';
import { createRouteCache } from './routing.js';
import { normalizeDeviceObservation, validateDeviceObservation } from './device-observation.js';

const json = (response, status, body) => {
  response.writeHead(status, { 'Content-Type': 'application/json; charset=utf-8' });
  response.end(JSON.stringify(body));
};

const readJson = async (request) => {
  let body = '';
  for await (const chunk of request) body += chunk;
  return JSON.parse(body || '{}');
};

export function createApi({ store, routeService, telemetryToken }) {
  const events = new EventEmitter();
  const routes = createRouteCache({ routeService: routeService ?? { enabled: false } });
  events.setMaxListeners(0);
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
        return json(response, 200, { status: 'ok', storage: store.storage ?? 'mongodb' });
      }
      if (request.method === 'GET' && url.pathname === '/api/ambulances') return json(response, 200, { ambulances: await store.listAmbulances() });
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
          const trip = await store.startTrip({ ambulanceId, tripId: randomUUID(), status: 'active', startedAt: new Date().toISOString() });
          events.emit('trip', trip);
          return json(response, 201, { trip });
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
        const digest = (value) => createHash('sha256').update(value).digest();
        if (!provided || !timingSafeEqual(digest(provided), digest(telemetryToken))) return json(response, 401, { error: 'Unauthorized' });
        const body = await readJson(request);
        const errors = validateDeviceObservation(body);
        if (errors.length) return json(response, 422, { errors });
        const observation = normalizeDeviceObservation(body);
        let result;
        try { result = await store.saveDeviceObservation(observation); }
        catch (error) { console.warn(`Device observation storage unavailable: ${error.message}`); return json(response, 503, { error: 'Durable telemetry storage unavailable. Retry later.' }); }
        if (result === 'conflict') return json(response, 409, { error: 'readingId was already used for different data.' });
        if (result === 'created') {
          try {
            const trip = await store.tripState(observation.ambulanceId);
            if (trip?.status === 'active' && trip.tripId === observation.tripId) {
              const { fingerprint, ...event } = observation;
              events.emit('deviceObservation', { ...event, receivedAt: new Date().toISOString() });
            }
          } catch (error) { console.warn(`Could not publish observation event: ${error.message}`); }
        }
        return json(response, result === 'created' ? 201 : 200, { accepted: true, readingId: observation.readingId, duplicate: result === 'duplicate', durable: true });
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
      console.error(error);
      return json(response, 500, { error: 'Internal server error' });
    }
  });
  return { server };
}
