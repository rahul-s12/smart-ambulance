import mqtt from 'mqtt';

const root = 'smart-ambulance/v1/gateways';
const topicPattern = /^smart-ambulance\/v1\/gateways\/([A-Za-z0-9_-]{1,64})\/observations$/;

export function createMqttIngestion({ url, username, password, allowInsecure = false, ingest, connect = mqtt.connect, logger = console }) {
  const endpoint = new URL(url);
  if (!['mqtt:', 'mqtts:'].includes(endpoint.protocol)) throw new Error('MQTT_URL must use mqtt:// or mqtts://.');
  if (endpoint.username || endpoint.password) throw new Error('Set broker credentials with MQTT_USERNAME and MQTT_PASSWORD, not in MQTT_URL.');
  if (endpoint.protocol !== 'mqtts:' && !allowInsecure) throw new Error('Use mqtts:// or explicitly enable MQTT_ALLOW_INSECURE for local testing.');
  if ((!username || !password) && !allowInsecure) throw new Error('MQTT_USERNAME and MQTT_PASSWORD are required outside insecure development mode.');
  const state = { connected: false, subscribed: false };
  const client = connect(url, { username: username || undefined, password: password || undefined, reconnectPeriod: 5000, clean: true, resubscribe: false });
  client.on('connect', () => {
    state.connected = true;
    client.subscribe(`${root}/+/observations`, { qos: 1 }, (error, granted) => {
      state.subscribed = !error && Array.isArray(granted) && granted.length === 1 && granted[0].qos === 1;
      if (!state.subscribed) logger.error('MQTT telemetry subscription failed.', error ?? 'Broker rejected subscription');
    });
  });
  client.on('offline', () => { state.connected = false; state.subscribed = false; });
  client.on('close', () => { state.connected = false; state.subscribed = false; });
  client.on('error', (error) => logger.warn(`MQTT connection error: ${error.message}`));
  client.on('message', (topic, payload, packet) => {
    void (async () => {
      const match = topicPattern.exec(topic);
      if (!match || packet.retain || payload.length > 8192) return;
      let body;
      try { body = JSON.parse(payload.toString('utf8')); } catch { return; }
      // An invalid or absent ID cannot safely be correlated with an application ack.
      if (typeof body?.readingId !== 'string' || body.readingId.trim() !== body.readingId || !body.readingId || body.readingId.length > 128) return;
      let result;
      try { result = await ingest(body); }
      catch (error) { logger.error(`MQTT ingestion failed: ${error.message}`); result = { status: 503, body: { error: 'Retry later.' } }; }
      const ack = {
        readingId: body.readingId,
        status: result.status === 200 || result.status === 201 ? 'accepted' : result.status >= 500 ? 'retry' : 'rejected',
        durable: result.body.durable === true,
        duplicate: result.body.duplicate === true,
        ...(result.body.error ? { error: result.body.error } : {}),
        ...(result.body.errors ? { errors: result.body.errors } : {}),
      };
      client.publish(`${root}/${match[1]}/acknowledgements`, JSON.stringify(ack), { qos: 1, retain: false }, (error) => {
        if (error) logger.warn(`MQTT acknowledgement publish failed: ${error.message}`);
      });
    })();
  });
  return { client, state, close: () => new Promise((resolve) => client.end(false, {}, resolve)) };
}
