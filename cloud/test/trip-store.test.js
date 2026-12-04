import assert from 'node:assert/strict';
import test from 'node:test';
import { InMemoryTelemetryStore, MongoTelemetryStore, ResilientTelemetryStore } from '../src/store.js';

test('Mongo trip start preserves the active trip after a unique-index race', async () => {
  const store = new MongoTelemetryStore({ uri: 'mongodb://127.0.0.1:27017', databaseName: 'test' });
  const active = { ambulanceId: 'AMB-1', tripId: 'existing', status: 'active' };
  store.trips = {
    async findOneAndUpdate(filter, update, options) {
      assert.deepEqual(filter, { ambulanceId: 'AMB-1', status: { $ne: 'active' } });
      assert.equal(options.upsert, true);
      assert.deepEqual(update.$unset, { endedAt: '' });
      throw Object.assign(new Error('duplicate key'), { code: 11000 });
    },
    async findOne() { return active; },
  };
  assert.deepEqual(await store.startOrGetActiveTrip({ ambulanceId: 'AMB-1', tripId: 'new', status: 'active' }), active);
  await store.close();
});

test('resilient store returns and mirrors the primary active trip on retry', async () => {
  const active = { ambulanceId: 'AMB-1', tripId: 'existing', status: 'active' };
  const primary = { async startOrGetActiveTrip() { return active; } };
  const fallback = new InMemoryTelemetryStore();
  const store = new ResilientTelemetryStore({ primary, fallback });
  store.primaryAvailable = true;
  const result = await store.startOrGetActiveTrip({ ambulanceId: 'AMB-1', tripId: 'new', status: 'active' });
  assert.deepEqual(result, active);
  assert.deepEqual(await fallback.tripState('AMB-1'), active);
});
