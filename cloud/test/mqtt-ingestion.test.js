import assert from 'node:assert/strict';
import test from 'node:test';
import { once } from 'node:events';
import { createServer } from 'node:net';
import { Aedes } from 'aedes';
import mqtt from 'mqtt';
import { createMqttIngestion } from '../src/mqtt-ingestion.js';
import { createObservationIngestion } from '../src/ingestion.js';

test('MQTT replies only after durable storage and handles redelivery', async (t) => {
  const broker = await Aedes.createBroker();
  const listener = createServer(broker.handle);
  listener.listen(0, '127.0.0.1'); await once(listener, 'listening');
  const url = `mqtt://127.0.0.1:${listener.address().port}`;
  const records = new Map(); let offline = false;
  const store = {
    async saveDeviceObservation(item) {
      if (offline) throw new Error('offline');
      const old = records.get(item.readingId);
      if (old) return old.fingerprint === item.fingerprint ? 'duplicate' : 'conflict';
      records.set(item.readingId, item); return 'created';
    },
    async tripState() { return { status: 'active', tripId: 'trip-1' }; },
  };
  const emitted = [];
  const service = createMqttIngestion({ url, allowInsecure: true, ingest: createObservationIngestion({ store, onObservation: (item) => emitted.push(item) }) });
  const phone = mqtt.connect(url);
  t.after(async () => {
    await new Promise((resolve) => phone.end(true, {}, resolve));
    await service.close();
    await new Promise((resolve) => listener.close(resolve));
    await broker.close();
  });
  await once(phone, 'connect');
  await new Promise((resolve, reject) => phone.subscribe('smart-ambulance/v1/gateways/phone-1/acknowledgements', { qos: 1 }, (error) => error ? reject(error) : resolve()));
  for (let attempt = 0; !service.state.subscribed && attempt < 100; attempt++) await new Promise((resolve) => setTimeout(resolve, 10));
  assert.equal(service.state.subscribed, true);
  const body = { schemaVersion: 1, readingId: 'reading-1', ambulanceId: 'AMB-1', tripId: 'trip-1', deviceId: 'esp', observedAt: '2026-11-12T10:00:00.000Z', metric: 'heartRateBpm', value: 78, unit: 'bpm', source: { type: 'ble', simulated: true } };
  async function send(item) {
    const response = once(phone, 'message');
    await new Promise((resolve, reject) => phone.publish('smart-ambulance/v1/gateways/phone-1/observations', JSON.stringify(item), { qos: 1 }, (error) => error ? reject(error) : resolve()));
    const [topic, payload, packet] = await response;
    assert.equal(topic, 'smart-ambulance/v1/gateways/phone-1/acknowledgements');
    assert.equal(packet.retain, false);
    return JSON.parse(payload.toString());
  }
  assert.deepEqual(await send(body), { readingId: 'reading-1', status: 'accepted', durable: true, duplicate: false });
  assert.equal(emitted.length, 1);
  assert.equal((await send(body)).duplicate, true);
  assert.equal(emitted.length, 1);
  const conflict = await send({ ...body, value: 79 });
  assert.equal(conflict.status, 'rejected'); assert.equal(conflict.durable, false);
  const invalid = await send({ ...body, readingId: 'invalid', unit: 'percent' });
  assert.equal(invalid.status, 'rejected'); assert.equal(invalid.durable, false);
  assert.match(invalid.errors.join(' '), /unit/);
  offline = true;
  const retry = await send({ ...body, readingId: 'reading-2' });
  assert.equal(retry.status, 'retry'); assert.equal(retry.durable, false);
  assert.equal(records.size, 1);
});

test('insecure broker requires explicit development opt-in', () => {
  assert.throws(() => createMqttIngestion({ url: 'mqtt://127.0.0.1:1883', ingest: async () => {} }), /MQTT_ALLOW_INSECURE/);
});
