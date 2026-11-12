import { normalizeDeviceObservation, validateDeviceObservation } from './device-observation.js';

export function createObservationIngestion({ store, onObservation = () => {} }) {
  return async (body) => {
    const errors = validateDeviceObservation(body);
    if (errors.length) return { status: 422, body: { errors } };
    const observation = normalizeDeviceObservation(body);
    let result;
    try { result = await store.saveDeviceObservation(observation); }
    catch (error) {
      console.warn(`Device observation storage unavailable: ${error.message}`);
      return { status: 503, body: { error: 'Durable telemetry storage unavailable. Retry later.' } };
    }
    if (result === 'conflict') return { status: 409, body: { error: 'readingId was already used for different data.' } };
    if (result === 'created') {
      try {
        const trip = await store.tripState(observation.ambulanceId);
        if (trip?.status === 'active' && trip.tripId === observation.tripId) {
          const { fingerprint, ...event } = observation;
          onObservation({ ...event, receivedAt: new Date().toISOString() });
        }
      } catch (error) { console.warn(`Could not publish observation event: ${error.message}`); }
    }
    return { status: result === 'created' ? 201 : 200, body: { accepted: true, readingId: observation.readingId, duplicate: result === 'duplicate', durable: true } };
  };
}
