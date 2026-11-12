import 'node:process';
import { setServers } from 'node:dns';
import { InMemoryTelemetryStore, MongoTelemetryStore, ResilientTelemetryStore } from './store.js';
import { createApi } from './server.js';
import { createOsrmRouteService } from './routing.js';

const required = (name) => {
  const value = process.env[name];
  if (!value) throw new Error(`${name} is required. Copy .env.example to .env and add a value.`);
  return value;
};

const config = {
  uri: required('MONGODB_URI'),
  databaseName: process.env.MONGODB_DATABASE ?? 'smart_ambulance_test',
  port: Number(process.env.PORT ?? 3000),
  ipFamily: Number(process.env.MONGODB_IP_FAMILY ?? 4),
  osrmBaseUrl: process.env.OSRM_BASE_URL,
  telemetryToken: process.env.TELEMETRY_INGEST_TOKEN,
};

// Some Wi-Fi DNS resolvers reject SRV lookups used by mongodb+srv URIs.
// This is optional and only changes DNS resolution for this Node process.
if (process.env.MONGODB_DNS_SERVER) {
  setServers([process.env.MONGODB_DNS_SERVER]);
}
const store = new ResilientTelemetryStore({
  primary: new MongoTelemetryStore({ uri: config.uri, databaseName: config.databaseName, family: config.ipFamily }),
  fallback: new InMemoryTelemetryStore(),
  onPrimaryError: (error) => console.warn(`MongoDB unavailable; serving this test session from memory. Will retry: ${error.message}`),
});
await store.connect();
const routeService = createOsrmRouteService({ baseUrl: config.osrmBaseUrl });
const { server } = createApi({ store, routeService, telemetryToken: config.telemetryToken });
await new Promise((resolve) => server.listen(config.port, resolve));
setInterval(() => { void store.reconnect(); }, 15000).unref();
console.log(`Smart Ambulance backend running at http://localhost:${config.port} using ${store.storage}; OSRM routing is ${routeService.enabled ? 'enabled' : 'disabled'}.`);

const stop = async () => {
  await new Promise((resolve) => server.close(resolve));
  await store.close();
};
process.on('SIGINT', () => stop().then(() => process.exit(0)));
process.on('SIGTERM', () => stop().then(() => process.exit(0)));
