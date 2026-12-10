import 'node:process';
import { setServers } from 'node:dns';
import { InMemoryTelemetryStore, MongoTelemetryStore, ResilientTelemetryStore } from './store.js';
import { createApi } from './server.js';
import { createOsrmRouteService } from './routing.js';
import { createMqttIngestion } from './mqtt-ingestion.js';
import { createCoapIngestion } from './coap-ingestion.js';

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
  gatewayApiToken: process.env.GATEWAY_API_TOKEN,
  dashboardApiToken: process.env.DASHBOARD_API_TOKEN,
  mqttUrl: process.env.MQTT_URL,
  mqttUsername: process.env.MQTT_USERNAME,
  mqttPassword: process.env.MQTT_PASSWORD,
  mqttAllowInsecure: process.env.MQTT_ALLOW_INSECURE === 'true',
  coapDemoEnabled: process.env.COAP_DEMO_INSECURE === 'true',
  coapToken: process.env.COAP_INGEST_TOKEN,
  coapHost: process.env.COAP_HOST ?? '127.0.0.1',
  coapPort: Number(process.env.COAP_PORT ?? 5683),
};

// Some Wi-Fi DNS resolvers reject SRV lookups used by mongodb+srv URIs.
// This is optional and only changes DNS resolution for this Node process.
if (process.env.MONGODB_DNS_SERVER) {
  setServers([process.env.MONGODB_DNS_SERVER]);
}
const store = new ResilientTelemetryStore({
  primary: new MongoTelemetryStore({ uri: config.uri, databaseName: config.databaseName, family: config.ipFamily }),
  fallback: new InMemoryTelemetryStore(),
  onPrimaryError: (error) => console.warn(`MongoDB unavailable; durable writes and trip state are unavailable. Will retry: ${error.message}`),
});
await store.connect();
const routeService = createOsrmRouteService({ baseUrl: config.osrmBaseUrl });
let mqttIngestion;
let coapIngestion;
const { server, ingestObservation } = createApi({ store, routeService, modelServiceUrl: process.env.MODEL_SERVICE_URL || null, experimentalRealSensorMl: process.env.EXPERIMENTAL_REAL_SENSOR_ML === 'true', telemetryToken: config.telemetryToken, gatewayApiToken: config.gatewayApiToken, dashboardApiToken: config.dashboardApiToken, mqttStatus: () => ({ configured: Boolean(mqttIngestion), connected: mqttIngestion?.state.connected ?? false, subscribed: mqttIngestion?.state.subscribed ?? false }) });
if (config.mqttUrl) {
  mqttIngestion = createMqttIngestion({ url: config.mqttUrl, username: config.mqttUsername, password: config.mqttPassword, allowInsecure: config.mqttAllowInsecure, ingest: ingestObservation });
}
if (config.coapDemoEnabled) {
  if (!Number.isInteger(config.coapPort) || config.coapPort < 1 || config.coapPort > 65535) throw new Error('COAP_PORT must be a valid port.');
  coapIngestion = createCoapIngestion({ token: config.coapToken, ingest: ingestObservation });
  await new Promise((resolve, reject) => coapIngestion.listen(config.coapPort, config.coapHost, (error) => error ? reject(error) : resolve()));
  console.warn(`Insecure demo CoAP enabled on ${config.coapHost}:${config.coapPort}; traffic and acknowledgements are not protected.`);
}
await new Promise((resolve) => server.listen(config.port, resolve));
setInterval(() => { void store.reconnect(); }, 15000).unref();
console.log(`Smart Ambulance backend running at http://localhost:${config.port} using ${store.storage}; OSRM routing is ${routeService.enabled ? 'enabled' : 'disabled'}.`);
if (!config.gatewayApiToken && !config.dashboardApiToken) console.warn('API access control is disabled for local development.');

const stop = async () => {
  if (coapIngestion) await new Promise((resolve) => coapIngestion.close(resolve));
  if (mqttIngestion) await mqttIngestion.close();
  await new Promise((resolve) => server.close(resolve));
  await store.close();
};
process.on('SIGINT', () => stop().then(() => process.exit(0)));
process.on('SIGTERM', () => stop().then(() => process.exit(0)));
