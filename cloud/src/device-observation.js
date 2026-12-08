import { createHash } from 'node:crypto';

const metrics = new Map([
  ['heartRateBpm', 'bpm'],
  ['spo2Percent', 'percent'],
  ['temperatureC', 'celsius'],
]);
const identifier = (value) => typeof value === 'string' && value.trim() === value && value.length > 0 && value.length <= 128;

// One BLE observation per record: different metrics arrive independently.
export function validateDeviceObservation(value) {
  if (!value || typeof value !== 'object' || Array.isArray(value)) return ['Observation must be an object.'];
  const errors = [];
  if (value.schemaVersion !== 1) errors.push('schemaVersion must be 1.');
  for (const name of ['readingId', 'ambulanceId', 'tripId', 'deviceId']) {
    if (!identifier(value[name])) errors.push(`${name} must be a non-empty identifier of at most 128 characters.`);
  }
  if (typeof value.observedAt !== 'string' || !/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d{1,3})?Z$/.test(value.observedAt) || Number.isNaN(Date.parse(value.observedAt))) errors.push('observedAt must be a UTC ISO timestamp.');
  if (!metrics.has(value.metric)) errors.push('metric must be heartRateBpm, spo2Percent, or temperatureC.');
  if (!Number.isFinite(value.value)) errors.push('value must be a finite number.');
  if (value.unit !== metrics.get(value.metric) || !metrics.has(value.metric)) errors.push('unit must match metric.');
  if (!['ble', 'app-demo'].includes(value.source?.type) || typeof value.source?.simulated !== 'boolean' || (value.source?.type === 'app-demo' && value.source.simulated !== true)) errors.push('source must identify BLE or simulated app-demo observations.');
  return errors;
}

export function normalizeDeviceObservation(value) {
  const observation = {
    schemaVersion: 1, readingId: value.readingId, ambulanceId: value.ambulanceId,
    tripId: value.tripId, deviceId: value.deviceId,
    observedAt: new Date(value.observedAt).toISOString(), metric: value.metric,
    value: value.value, unit: value.unit,
    source: { type: value.source.type, simulated: value.source.simulated },
  };
  return { ...observation, fingerprint: createHash('sha256').update(JSON.stringify(observation)).digest('hex') };
}
