import test from 'node:test';
import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import vm from 'node:vm';

test('dashboard clears ended trips and ignores late locations', async () => {
  const elements = new Map();
  const element = (selector) => {
    if (!elements.has(selector)) elements.set(selector, {
      textContent: '', value: '', className: '', clientWidth: 500, clientHeight: 200,
      setAttribute(name, value) { this[name] = value; }, removeAttribute(name) { delete this[name]; }, focus() {},
      replaceChildren() {}, append() {}, add(option) { this.value ||= option.value; }, addEventListener() {},
      content: { cloneNode() { return { querySelector: element }; } },
      getContext: () => ({ scale() {}, clearRect() {}, beginPath() {}, moveTo() {}, lineTo() {}, stroke() {}, fillText() {} }),
    });
    return elements.get(selector);
  };
  let stream;
  class FakeEventSource {
    constructor() { this.listeners = {}; stream = this; }
    addEventListener(name, fn) { this.listeners[name] = fn; }
    close() {}
    emit(name, data) { this.listeners[name]({ data: JSON.stringify(data) }); }
  }
  const trip = { ambulanceId: 'A', tripId: 'one', status: 'active' };
  const location = { ambulanceId: 'A', tripId: 'one', latitude: 12, longitude: 77, capturedAt: new Date().toISOString(), route: { distanceMeters: 1000, durationSeconds: 120, eta: new Date().toISOString(), routedAt: new Date().toISOString() } };
  const responses = { '/health': { storage: 'mongodb' }, '/api/ambulances': { ambulances: [{ ambulanceId: 'A' }] }, '/api/ambulances/A/observations?limit=100': { trip, observations: [] }, '/api/ambulances/A/location': { trip, location } };
  const listeners = {};
  const window = { location: { hash: '#readings' }, addEventListener(name, callback) { listeners[name] = callback; } };
  const context = { document: { querySelector: element }, window, devicePixelRatio: 1, Option: class { constructor(label, value) { this.value = value; } }, EventSource: FakeEventSource, fetch: async (path) => ({ ok: true, json: async () => responses[path] }), setInterval() {}, Intl, Date, Number, Math, console };
  vm.runInNewContext(await readFile(new URL('../app.js', import.meta.url), 'utf8'), context);
  await new Promise((resolve) => setImmediate(resolve));
  assert.match(element('#etaTitle').textContent, /Estimated arrival/);
  const reading = { ambulanceId: 'A', tripId: 'one', readingId: 'r1', metric: 'heartRateBpm', value: 80, observedAt: '2026-11-12T12:00:00.000Z', source: { type: 'ble', simulated: true } };
  stream.emit('device-observation', reading);
  assert.equal(element('#commandPage').hidden, true);
  assert.equal(element('#readingsPage').hidden, false);
  assert.equal(element('.reading-value').textContent, '80 BPM');
  const initialStream = stream;
  window.location.hash = '#command';
  listeners.hashchange();
  assert.equal(element('#readingsPage').hidden, true);
  assert.equal(element('#commandPage').hidden, false);
  assert.equal(element('#commandLink')['aria-current'], 'page');
  assert.equal(stream, initialStream);
  assert.equal(element('#heartRate').textContent, '80');
  assert.match(element('#heartStatus').textContent, /simulated/);
  stream.emit('device-observation', { ...reading, readingId: 'old', value: 65, observedAt: '2026-11-12T11:00:00.000Z' });
  assert.equal(element('#heartRate').textContent, '80');
  stream.emit('device-observation', { ...reading, readingId: 'oxygen', metric: 'spo2Percent', value: 98 });
  assert.equal(element('#spo2').textContent, '98');
  assert.equal(element('#temperature').textContent, '—');
  stream.emit('device-observation', { ...reading, readingId: 'demo', value: 120, observedAt: '2026-11-12T12:00:01.000Z', source: { type: 'app-demo', simulated: true } });
  assert.equal(element('#heartRate').textContent, '120');
  assert.match(element('#heartStatus').textContent, /App demo/);
  assert.match(element('#sourceLabel').textContent, /App demo/);
  stream.emit('trip', { ...trip, status: 'ended' });
  assert.equal(element('#heartRate').textContent, '—');
  stream.emit('device-observation', reading);
  assert.equal(element('#heartRate').textContent, '—');
  assert.equal(element('#locationTitle').textContent, 'Trip ended');
  assert.equal(element('#etaTitle').textContent, 'ETA unavailable');
  stream.emit('location', location);
  assert.equal(element('#locationTitle').textContent, 'Trip ended');
  stream.emit('trip', { ...trip, tripId: 'two' });
  stream.emit('location', location);
  assert.equal(element('#locationTitle').textContent, 'Location unavailable');
});
