import { MongoClient } from 'mongodb';

export class MongoTelemetryStore {
  constructor({ uri, databaseName, family = 4 }) {
    this.client = new MongoClient(uri, {
      family,
      serverSelectionTimeoutMS: 10000,
    });
    this.databaseName = databaseName;
  }

  async connect() {
    await this.client.connect();
    this.readings = this.client.db(this.databaseName).collection('telemetry_readings');
    this.locations = this.client.db(this.databaseName).collection('ambulance_locations');
    this.trips = this.client.db(this.databaseName).collection('ambulance_trip_state');
    this.deviceObservations = this.client.db(this.databaseName).collection('device_observations');
    await this.readings.createIndex({ readingId: 1 }, { unique: true });
    await this.readings.createIndex({ ambulanceId: 1, observedAt: -1 });
    await this.locations.createIndex({ ambulanceId: 1, capturedAt: -1 });
    await this.trips.createIndex({ ambulanceId: 1 }, { unique: true });
    await this.deviceObservations.createIndex({ readingId: 1 }, { unique: true });
    await this.deviceObservations.createIndex({ ambulanceId: 1, observedAt: -1 });
  }

  async close() { await this.client.close(); }
  async save(reading) { await this.readings.insertOne(reading); return reading; }
  async latest(ambulanceId) { return this.readings.findOne({ ambulanceId }, { sort: { observedAt: -1 }, projection: { _id: 0 } }); }
  async listAmbulances() { return this.trips.find({}, { projection: { _id: 0, ambulanceId: 1, status: 1 } }).sort({ ambulanceId: 1 }).toArray(); }
  async history(ambulanceId, limit) { return this.readings.find({ ambulanceId }, { projection: { _id: 0 } }).sort({ observedAt: -1 }).limit(limit).toArray(); }
  async saveLocation(location) { await this.locations.insertOne(location); return location; }
  async latestLocation(ambulanceId, tripId) { return this.locations.findOne({ ambulanceId, ...(tripId ? { tripId } : {}) }, { sort: { capturedAt: -1 }, projection: { _id: 0 } }); }
  async tripState(ambulanceId) { return this.trips.findOne({ ambulanceId }, { projection: { _id: 0 } }); }
  async startTrip(trip) { await this.trips.replaceOne({ ambulanceId: trip.ambulanceId }, trip, { upsert: true }); return trip; }
  async startOrGetActiveTrip(trip) {
    try {
      return await this.trips.findOneAndUpdate(
        { ambulanceId: trip.ambulanceId, status: { $ne: 'active' } },
        { $set: trip, $unset: { endedAt: '' } },
        { upsert: true, returnDocument: 'after', projection: { _id: 0 } },
      );
    } catch (error) {
      // A unique ambulanceId prevents competing starts from replacing the winner.
      if (error?.code !== 11000) throw error;
      const active = await this.tripState(trip.ambulanceId);
      if (active?.status === 'active') return active;
      throw error;
    }
  }
  async endTrip(ambulanceId, tripId, endedAt) { return this.trips.findOneAndUpdate({ ambulanceId, tripId, status: 'active' }, { $set: { status: 'ended', endedAt } }, { returnDocument: 'after', projection: { _id: 0 } }); }
  async saveDeviceObservation(observation) {
    try { await this.deviceObservations.insertOne({ ...observation, receivedAt: new Date().toISOString() }); return 'created'; }
    catch (error) {
      if (error?.code !== 11000) throw error;
      const existing = await this.deviceObservations.findOne({ readingId: observation.readingId });
      return existing?.fingerprint === observation.fingerprint ? 'duplicate' : 'conflict';
    }
  }
  async deviceHistory(ambulanceId, tripId, limit) { return this.deviceObservations.find({ ambulanceId, tripId }, { projection: { _id: 0, fingerprint: 0 } }).sort({ observedAt: -1, readingId: -1 }).limit(limit).toArray(); }
}

export class InMemoryTelemetryStore {
  constructor() { this.items = []; this.locations = []; this.trips = new Map(); }
  async connect() {}
  async close() {}
  async save(reading) { this.items.push(reading); return reading; }
  async latest(ambulanceId) { return this.items.filter((item) => item.ambulanceId === ambulanceId).at(-1) ?? null; }
  async listAmbulances() { return [...this.trips.values()].map(({ ambulanceId, status }) => ({ ambulanceId, status })); }
  async history(ambulanceId, limit) { return this.items.filter((item) => item.ambulanceId === ambulanceId).slice(-limit).reverse(); }
  async saveLocation(location) { this.locations.push(location); return location; }
  async latestLocation(ambulanceId, tripId) { return this.locations.filter((item) => item.ambulanceId === ambulanceId && (!tripId || item.tripId === tripId)).sort((a, b) => Date.parse(b.capturedAt) - Date.parse(a.capturedAt))[0] ?? null; }
  async tripState(ambulanceId) { return this.trips.get(ambulanceId) ?? null; }
  async startTrip(trip) { this.trips.set(trip.ambulanceId, trip); return trip; }
  async startOrGetActiveTrip(trip) {
    const current = this.trips.get(trip.ambulanceId);
    if (current?.status === 'active') return current;
    this.trips.set(trip.ambulanceId, trip);
    return trip;
  }
  async endTrip(ambulanceId, tripId, endedAt) { const trip = this.trips.get(ambulanceId); if (!trip || trip.tripId !== tripId || trip.status !== 'active') return null; const ended = { ...trip, status: 'ended', endedAt }; this.trips.set(ambulanceId, ended); return ended; }
}

/**
 * Keeps the dashboard test feed running when Atlas is unavailable, while
 * retrying MongoDB in the background. The health endpoint always reports
 * which storage is currently serving data.
 */
export class ResilientTelemetryStore {
  constructor({ primary, fallback, onPrimaryError = console.warn }) {
    this.primary = primary;
    this.fallback = fallback;
    this.onPrimaryError = onPrimaryError;
    this.primaryAvailable = false;
    this.lastPrimaryErrorMessage = null;
  }

  get storage() { return this.primaryAvailable ? 'mongodb' : 'memory-fallback'; }

  async connect() {
    await this.fallback.connect();
    try {
      await this.primary.connect();
      this.primaryAvailable = true;
      this.lastPrimaryErrorMessage = null;
      for (const reading of this.fallback.items) {
        try { await this.primary.save(reading); } catch (error) {
          if (error?.code !== 11000) throw error;
        }
      }
      for (const location of this.fallback.locations) {
        await this.primary.locations.updateOne({ locationId: location.locationId }, { $setOnInsert: location }, { upsert: true });
      }
      for (const trip of this.fallback.trips.values()) await this.primary.startTrip(trip);
    } catch (error) {
      this.primaryAvailable = false;
      this.reportPrimaryError(error);
    }
  }

  async reconnect() {
    if (!this.primaryAvailable) await this.connect();
  }

  async close() {
    await this.fallback.close();
    if (this.primaryAvailable) await this.primary.close();
  }

  async save(reading) {
    await this.fallback.save(reading);
    if (!this.primaryAvailable) return reading;
    try {
      await this.primary.save(reading);
    } catch (error) {
      this.primaryAvailable = false;
      this.reportPrimaryError(error);
    }
    return reading;
  }

  async latest(ambulanceId) {
    return this.primaryAvailable ? this.primary.latest(ambulanceId) : this.fallback.latest(ambulanceId);
  }

  async listAmbulances() {
    return this.primaryAvailable ? this.primary.listAmbulances() : this.fallback.listAmbulances();
  }

  async history(ambulanceId, limit) {
    return this.primaryAvailable ? this.primary.history(ambulanceId, limit) : this.fallback.history(ambulanceId, limit);
  }

  async saveLocation(location) {
    await this.fallback.saveLocation(location);
    if (!this.primaryAvailable) return location;
    try { await this.primary.saveLocation(location); } catch (error) {
      this.primaryAvailable = false;
      this.reportPrimaryError(error);
    }
    return location;
  }

  async latestLocation(ambulanceId, tripId) {
    return this.primaryAvailable ? this.primary.latestLocation(ambulanceId, tripId) : this.fallback.latestLocation(ambulanceId, tripId);
  }

  async tripState(ambulanceId) { return this.primaryAvailable ? this.primary.tripState(ambulanceId) : this.fallback.tripState(ambulanceId); }
  async saveDeviceObservation(observation) {
    if (!this.primaryAvailable) throw new Error('Durable telemetry storage unavailable');
    try { return await this.primary.saveDeviceObservation(observation); }
    catch (error) { this.primaryAvailable = false; this.reportPrimaryError(error); throw error; }
  }
  async deviceHistory(ambulanceId, tripId, limit) {
    if (!this.primaryAvailable) throw new Error('Durable telemetry storage unavailable');
    return this.primary.deviceHistory(ambulanceId, tripId, limit);
  }
  async startTrip(trip) {
    await this.fallback.startTrip(trip);
    if (this.primaryAvailable) try { await this.primary.startTrip(trip); } catch (error) { this.primaryAvailable = false; this.reportPrimaryError(error); }
    return trip;
  }
  async startOrGetActiveTrip(trip) {
    if (this.primaryAvailable) {
      try {
        const result = await this.primary.startOrGetActiveTrip(trip);
        await this.fallback.startTrip(result);
        return result;
      } catch (error) {
        this.primaryAvailable = false;
        this.reportPrimaryError(error);
      }
    }
    return this.fallback.startOrGetActiveTrip(trip);
  }
  async endTrip(ambulanceId, tripId, endedAt) {
    if (this.primaryAvailable) {
      try {
        const ended = await this.primary.endTrip(ambulanceId, tripId, endedAt);
        if (ended) await this.fallback.startTrip(ended);
        return ended;
      } catch (error) { this.primaryAvailable = false; this.reportPrimaryError(error); }
    }
    return this.fallback.endTrip(ambulanceId, tripId, endedAt);
  }

  reportPrimaryError(error) {
    const message = error?.message ?? String(error);
    if (message === this.lastPrimaryErrorMessage) return;
    this.lastPrimaryErrorMessage = message;
    this.onPrimaryError(error);
  }
}
