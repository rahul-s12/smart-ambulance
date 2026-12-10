const $ = (selector) => document.querySelector(selector);
const state = { ambulanceId: null, readings: [], location: null, trip: null, stream: null, polling: null, generation: 0, locationRevision: 0, observationRevision: 0, predictionSignature: null, predictionGeneration: 0, predictionInFlight: false, predictionRetryAt: 0, predictionObservedAt: null, predictionInputType: null, activeInputType: null, example: false, alertStates: {}, alertTimer: null, demoContext: null };
const predictionMaxAgeMs = 120000;
const isFresh = (observedAt) => Number.isFinite(Date.parse(observedAt)) && Date.now() - Date.parse(observedAt) < predictionMaxAgeMs;
const metric = (name, value, suffix = '') => { $(name).textContent = value == null ? '—' : `${value}${suffix}`; };
const dateTime = (value) => new Intl.DateTimeFormat(undefined, { hour: '2-digit', minute: '2-digit', second: '2-digit' }).format(new Date(value));

function setConnection(kind, message) {
  $('#statusDot').className = `status-dot ${kind}`;
  $('#connectionText').textContent = message;
}
function drawChart(readings) {
  if ($('#commandPage').hidden) return;
  const times = readings.map((reading) => Date.parse(reading.observedAt)).filter(Number.isFinite);
  const firstTime = times.length ? Math.min(...times) : 0;
  const lastTime = times.length ? Math.max(...times) : 0;
  const charts = [
    { selector: '#heartRateChart', metric: 'heartRateBpm', color: '#ff786b', padding: 5, digits: 0 },
    { selector: '#spo2Chart', metric: 'spo2Percent', color: '#6bb6ff', padding: 1, digits: 0 },
    { selector: '#temperatureChart', metric: 'temperatureC', color: '#ffd166', padding: 0.2, digits: 1 },
  ];
  for (const chart of charts) {
    const canvas = $(chart.selector); const context = canvas.getContext('2d'); const ratio = devicePixelRatio || 1;
    const width = canvas.clientWidth; const height = canvas.clientHeight;
    canvas.width = width * ratio; canvas.height = height * ratio;
    context.scale(ratio, ratio); context.clearRect(0, 0, width, height);
    const left = 52, right = 16, top = 18, bottom = 28;
    const points = readings.filter((reading) => reading.metric === chart.metric && Number.isFinite(reading.value) && Number.isFinite(Date.parse(reading.observedAt)))
      .sort((a, b) => Date.parse(a.observedAt) - Date.parse(b.observedAt));
    context.fillStyle = '#aabbd7'; context.font = '11px system-ui';
    if (!points.length) { context.fillText('Awaiting readings…', left, height / 2); continue; }
    const values = points.map((point) => point.value);
    const minimum = Math.min(...values), maximum = Math.max(...values);
    const padding = Math.max(chart.padding, (maximum - minimum) * 0.15);
    const low = minimum - padding, high = maximum + padding;
    context.strokeStyle = 'rgba(214,232,255,.12)'; context.lineWidth = 1;
    for (let line = 0; line <= 2; line++) {
      const y = top + (height - top - bottom) * line / 2;
      context.beginPath(); context.moveTo(left, y); context.lineTo(width - right, y); context.stroke();
      context.fillText((high - (high - low) * line / 2).toFixed(chart.digits), 2, y + 4);
    }
    context.fillText(dateTime(firstTime), left, height - 5);
    if (lastTime !== firstTime && width > 200) context.fillText(dateTime(lastTime), width - right - 65, height - 5);
    context.strokeStyle = chart.color; context.lineWidth = 2.5; context.lineJoin = 'round'; context.beginPath();
    points.forEach((point, index) => {
      const x = firstTime === lastTime ? (left + width - right) / 2 : left + (width - left - right) * (Date.parse(point.observedAt) - firstTime) / (lastTime - firstTime);
      const y = top + (height - top - bottom) * (1 - (point.value - low) / (high - low));
      if (index === 0) context.moveTo(x, y); else context.lineTo(x, y);
      if (points.length === 1) context.lineTo(x + 0.1, y);
    });
    context.stroke();
  }
}
function renderReadings(readings) {
  const body = $('#readingsBody'); body.replaceChildren();
  if (!readings.length) { body.innerHTML = '<tr><td colspan="4" class="empty">No observations for this active trip.</td></tr>'; drawChart([]); $('#trendWindow').textContent = 'No observations yet'; return; }
  const template = $('#rowTemplate');
  readings.slice(0, 8).forEach((reading) => { const fragment = template.content.cloneNode(true); fragment.querySelector('.reading-time').textContent = dateTime(reading.observedAt); fragment.querySelector('.reading-metric').textContent = metricName(reading.metric); fragment.querySelector('.reading-value').textContent = formatObservation(reading); fragment.querySelector('.reading-source').textContent = sourceName(reading); body.append(fragment); });
  drawChart(readings); $('#trendWindow').textContent = `${readings.length} latest observations`;
}
const metricNames = { heartRateBpm: 'Heart rate', spo2Percent: 'SpO₂', temperatureC: 'Temperature' };
const metricUnits = { heartRateBpm: 'BPM', spo2Percent: '%', temperatureC: '°C' };
const metricName = (name) => metricNames[name] ?? 'Unknown';
const sourceName = (reading) => reading.source?.type === 'app-demo' ? 'App demo · simulated' : reading.deviceId === 'software-demo-no-hardware' ? 'Software · simulated · no hardware' : reading.source?.simulated === true ? 'ESP32 · simulated' : reading.source?.simulated === false ? 'ESP32 · device' : 'ESP32 · source unknown';
const formatObservation = (reading) => `${reading.metric === 'temperatureC' ? reading.value.toFixed(1) : reading.value} ${metricUnits[reading.metric] ?? ''}`;
function renderLatest() {
  if (state.example) return;
  $('#unitName').textContent = state.ambulanceId ?? '—';
  const latest = state.readings[0];
  $('#sourceLabel').textContent = latest ? sourceName(latest) : 'No ESP32 observations';
  $('#lastUpdated').textContent = latest ? `Latest observation: ${age(latest.observedAt)}` : 'No telemetry received';
  for (const [name, valueSelector, statusSelector] of [['heartRateBpm', '#heartRate', '#heartStatus'], ['spo2Percent', '#spo2', '#spo2Status'], ['temperatureC', '#temperature', '#temperatureStatus']]) {
    const reading = state.readings.find((item) => item.metric === name);
    metric(valueSelector, reading ? (name === 'temperatureC' ? reading.value.toFixed(1) : reading.value) : null);
    $(statusSelector).textContent = reading ? `${age(reading.observedAt)} · ${sourceName(reading)}` : 'Awaiting observation';
  }
}
function age(value) {
  const time = Date.parse(value); if (!Number.isFinite(time)) return 'Time unavailable';
  const seconds = Math.max(0, Math.floor((Date.now() - time) / 1000));
  const elapsed = seconds < 60 ? `${seconds} sec ago` : `${Math.floor(seconds / 60)} min ago`;
  return `${elapsed}${seconds >= 120 ? ' — stale' : ''}`;
}
function renderLocation(location) {
  state.location = location;
  if (!location) {
    const ended = state.trip?.status === 'ended';
    $('#locationTitle').textContent = ended ? 'Trip ended' : 'Location unavailable'; $('#locationDetails').textContent = ended ? 'No active trip for this ambulance.' : 'Waiting for an active trip and phone GPS update.'; $('#locationAge').textContent = '';
    $('#etaTitle').textContent = 'ETA unavailable'; $('#etaDetails').textContent = ended ? 'The trip has ended.' : 'Waiting for a route estimate.'; $('#routeAge').textContent = ''; return;
  }
  $('#locationTitle').textContent = 'Last reported location';
  $('#locationDetails').textContent = `${Number(location.latitude).toFixed(6)}, ${Number(location.longitude).toFixed(6)}${Number.isFinite(location.accuracyMeters) ? ` · ±${Math.round(location.accuracyMeters)} m` : ''}`;
  $('#locationAge').textContent = `GPS fix: ${age(location.capturedAt)}`;
  const route = location.route;
  if (!route || !Number.isFinite(route.distanceMeters) || !Number.isFinite(route.durationSeconds) || !Number.isFinite(Date.parse(route.eta))) {
    $('#etaTitle').textContent = 'ETA unavailable'; $('#etaDetails').textContent = 'No route estimate for this location.'; $('#routeAge').textContent = ''; return;
  }
  $('#etaTitle').textContent = `Estimated arrival ${dateTime(route.eta)}`;
  $('#etaDetails').textContent = `${(route.distanceMeters / 1000).toFixed(1)} km · ${Math.ceil(route.durationSeconds / 60)} min${location.destination?.hospitalName ? ` · ${location.destination.hospitalName}` : ''}`;
  $('#routeAge').textContent = `Route calculated: ${age(route.routedAt)}`;
}
function setObservations(observations) {
  const context = JSON.stringify([state.ambulanceId, state.trip?.tripId, state.trip?.status]);
  if (context !== state.demoContext) {
    state.demoContext = context; state.example = false; state.predictionSignature = null; state.predictionGeneration++; state.predictionRetryAt = 0; state.activeInputType = null;
    markPredictionsUnavailable('Waiting for observations in the active trip.');
    resetAlertStates(); $('#modelMode').textContent = 'Live trip observations';
  }
  state.readings = observations.filter((item) => item.ambulanceId === state.ambulanceId && item.tripId === state.trip?.tripId && (item.source?.type === 'ble' || (item.source?.type === 'app-demo' && item.source.simulated === true)) && Object.hasOwn(metricNames, item.metric) && Number.isFinite(item.value) && Number.isFinite(Date.parse(item.observedAt)))
    .sort((a, b) => Date.parse(b.observedAt) - Date.parse(a.observedAt) || String(b.readingId).localeCompare(String(a.readingId))).slice(0, 100);
  renderLatest(); renderReadings(state.readings); updateDemoPredictions();
}
async function request(path, options) { const response = await fetch(path, options); if (!response.ok) throw new Error(`Cloud request failed (${response.status})`); return response.json(); }
async function loadDashboard() {
  const generation = ++state.generation;
  if (!state.example) state.predictionSignature = null;
  try {
    setConnection('', 'Connecting to cloud…'); const health = await request('/health'); $('#storageLabel').textContent = health.storage === 'mongodb' ? 'MongoDB cloud connected' : health.storage === 'demo-memory' ? 'Demo only · temporary memory · no hardware' : 'Memory fallback active';
    const units = await request('/api/ambulances'); const ambulances = units.ambulances ?? []; const select = $('#ambulanceSelect'); const previous = state.ambulanceId;
    select.replaceChildren(); if (previous && !ambulances.some((unit) => unit.ambulanceId === previous)) select.add(new Option(previous, previous)); ambulances.forEach(({ ambulanceId }) => { const option = new Option(ambulanceId, ambulanceId); if (ambulanceId === previous) option.selected = true; select.add(option); });
    state.ambulanceId = select.value || ambulances[0]?.ambulanceId || null; if (!state.ambulanceId) throw new Error('No ambulances are currently reporting telemetry.');
    const id = state.ambulanceId;
    const revision = state.locationRevision;
    const observationRevision = state.observationRevision;
    const [history, locationResult] = await Promise.all([request(`/api/ambulances/${encodeURIComponent(id)}/observations?limit=100`).then((result) => ({ result })).catch((error) => ({ error })), request(`/api/ambulances/${encodeURIComponent(id)}/location`).then((result) => ({ result })).catch((error) => ({ error }))]);
    if (generation !== state.generation || id !== state.ambulanceId) return;
    if (revision === state.locationRevision) {
      state.trip = locationResult.result?.trip ?? null;
      renderLocation(state.trip?.status === 'active' && locationResult.result?.location?.tripId === state.trip.tripId ? locationResult.result.location : null);
      if (locationResult.error) $('#locationDetails').textContent = 'Location endpoint unavailable. Check the cloud backend version.';
    }
    if (observationRevision === state.observationRevision && revision === state.locationRevision) {
      const historyTrip = history.result?.trip;
      setObservations(historyTrip?.status === 'active' && historyTrip.tripId === state.trip?.tripId ? history.result.observations ?? [] : []);
      if (history.error) $('#lastUpdated').textContent = 'Device observations unavailable';
    }
    setConnection('online', health.storage === 'mongodb' ? 'Cloud connected' : 'Demo connected — temporary storage'); connectStream();
  } catch (error) { if (generation !== state.generation) return; setConnection('offline', 'Cloud backend unavailable'); $('#storageLabel').textContent = 'Connection unavailable'; $('#lastUpdated').textContent = error.message; if (!state.example) { state.predictionGeneration++; state.predictionSignature = null; markPredictionsUnavailable('Cloud connection unavailable.'); } }
}
function connectStream() {
  state.stream?.close(); if (!state.ambulanceId) return; state.stream = new EventSource('/api/stream');
  state.stream.addEventListener('device-observation', (event) => { const reading = JSON.parse(event.data); if (reading.ambulanceId !== state.ambulanceId || state.trip?.status !== 'active' || reading.tripId !== state.trip.tripId) return; state.observationRevision++; setObservations([reading, ...state.readings.filter((item) => item.readingId !== reading.readingId)]); setConnection('online', 'Live cloud feed'); });
  state.stream.addEventListener('trip', (event) => { const trip = JSON.parse(event.data); if (trip.ambulanceId !== state.ambulanceId) return; state.locationRevision++; state.observationRevision++; state.trip = trip; renderLocation(null); setObservations([]); });
  state.stream.addEventListener('location', (event) => { const location = JSON.parse(event.data); if (location.ambulanceId !== state.ambulanceId || state.trip?.status !== 'active' || location.tripId !== state.trip.tripId) return; state.locationRevision++; renderLocation(location); });
  state.stream.onerror = () => { setConnection('offline', 'Live feed interrupted — retrying'); if (!state.example) { state.predictionGeneration++; state.predictionSignature = null; markPredictionsUnavailable('Live feed interrupted.'); } };
}
// The models have binary labels only. These outputs are not a clinical assessment.
const demoAlertLabels = { heart_rate: 'High', spo2: 'Low', temperature: 'Abnormal' };
const predictionKeys = { heart: 'heart_rate', spo2: 'spo2', temperature: 'temperature' };
function demoSeverity(name, label) {
  if (label === 'Normal') return 'Normal';
  return label === demoAlertLabels[name] ? 'Abnormal' : null;
}

// Demonstration rule only: this combines three binary outputs. It is not a
// trained or validated model of an individual patient's clinical severity.
function overallDemoClassification(predictions, reading) {
  if (!['simulation', 'device'].includes(reading?.source?.type)) return { status: 'unavailable', reason: 'Unsupported reading source.' };
  const signals = [
    ['heart_rate', 'Heart rate', 'heartRateBpm', ' BPM'],
    ['spo2', 'SpO₂', 'spo2Percent', '%'],
    ['temperature', 'Temperature', 'temperatureC', ' °C'],
  ];
  const drivers = [];
  for (const [name, title, metric, unit] of signals) {
    const prediction = predictions?.[name];
    const severity = prediction?.status === 'available' ? demoSeverity(name, prediction.label) : null;
    const value = reading.metrics?.[metric];
    if (!severity || !Number.isFinite(value)) return { status: 'unavailable', reason: 'Waiting for all three valid vital-sign results.' };
    if (severity === 'Abnormal') drivers.push(`${title}: ${prediction.label} (${value}${unit})`);
  }
  return drivers.length ? { status: 'critical', reason: `Triggered by ${drivers.join('; ')}.` } : { status: 'normal', reason: 'All three models returned Normal.' };
}
function setOverallUnavailable(reason) {
  $('#overallStatus').textContent = 'Unavailable';
  $('#overallStatus').className = 'unavailable';
  $('#overallReason').textContent = reason;
  $('#overallTime').textContent = '';
}
function renderOverall(predictions, reading) {
  const result = overallDemoClassification(predictions, reading);
  if (result.status === 'unavailable') { setOverallUnavailable(result.reason); return; }
  const mode = reading.source.type === 'device' ? 'experimental' : 'demo';
  $('#overallStatus').textContent = result.status === 'critical' ? `Abnormal · ${mode}` : `Normal · ${mode}`;
  $('#overallStatus').className = result.status;
  $('#overallReason').textContent = result.reason;
  const when = reading.observedAt && !Number.isNaN(Date.parse(reading.observedAt)) ? new Date(reading.observedAt).toLocaleString() : 'unknown';
  $('#overallTime').textContent = `Reading: ${when}`;
}

function dismissAlertPopup() {
  clearTimeout(state.alertTimer);
  state.alertTimer = null;
  $('#alertPopup').hidden = true;
}
function resetAlertStates() {
  state.alertStates = {};
  dismissAlertPopup();
}
function updateAlertPopup(predictions, reading) {
  const vitalSigns = [
    ['heart_rate', 'Heart rate', 'heartRateBpm', ' BPM'],
    ['spo2', 'SpO₂', 'spo2Percent', '%'],
    ['temperature', 'Temperature', 'temperatureC', ' °C'],
  ];
  const newAlerts = [];
  for (const [name, title, metricName, unit] of vitalSigns) {
    const prediction = predictions?.[name];
    if (prediction?.status !== 'available' || typeof prediction.label !== 'string') continue;
    const severity = demoSeverity(name, prediction.label);
    if (!severity) continue;
    const next = severity === 'Normal' ? null : prediction.label;
    if (next && state.alertStates[name] !== next) {
      const value = reading.metrics?.[metricName];
      newAlerts.push(`${title}: ${next}${Number.isFinite(value) ? ` (${value}${unit})` : ''}`);
    }
    state.alertStates[name] = next;
  }
  if (!newAlerts.length) return;
  $('#alertPopupMessage').textContent = newAlerts.join(' · ');
  $('#alertPopupTitle').textContent = reading.source.type === 'device' ? 'Experimental model result' : 'Simulated model alert';
  $('#alertPopupTime').textContent = `Reading: ${reading.observedAt && !Number.isNaN(Date.parse(reading.observedAt)) ? new Date(reading.observedAt).toLocaleString() : 'time unavailable'}`;
  $('#alertPopup').hidden = false;
  clearTimeout(state.alertTimer);
  state.alertTimer = setTimeout(dismissAlertPopup, 5000);
}

function renderPrediction(prefix, prediction, result) {
  const label = $(`#${prefix}Prediction`), time = $(`#${prefix}PredictionTime`), evalElement = $(`#${prefix}Evaluation`);
  if (prediction?.status !== 'available') {
    label.textContent = 'Unavailable'; label.className = 'pending'; time.textContent = ''; evalElement.textContent = 'Evaluation unavailable'; return;
  }
  const severity = demoSeverity(predictionKeys[prefix], prediction.label);
  if (!severity) { label.textContent = 'Unavailable'; label.className = 'pending'; time.textContent = 'Unknown model label'; evalElement.textContent = 'Evaluation unavailable'; return; }
  const abnormal = severity === 'Abnormal';
  label.textContent = result.inputType === 'real-sensor' ? `${prediction.label} · experimental` : abnormal ? 'Abnormal · demo' : 'Normal';
  label.className = abnormal ? 'alert' : '';
  const when = result.observedAt && !Number.isNaN(Date.parse(result.observedAt)) ? new Date(result.observedAt).toLocaleString() : 'unknown';
  time.textContent = abnormal ? `Model label: ${prediction.label} · Reading: ${when}` : `Reading: ${when}`;
  const e = prediction.evaluation;
  const pct = (v) => typeof v === 'number' && Number.isFinite(v) ? `${(100 * v).toFixed(2)}%` : '—';
  const score = (v) => typeof v === 'number' && Number.isFinite(v) ? v.toFixed(4) : '—';
  evalElement.textContent = e ? `${e.modelName ?? 'Model'} — holdout (n=${e.testRows ?? '—'}): accuracy ${pct(e.accuracy)}, AUC ${score(e.rocAuc)}. ${e.positiveLabel} class: precision ${pct(e.precision)}, recall ${pct(e.recall)}, F1 ${score(e.f1)}.` : 'Evaluation unavailable';
}

const demoMetrics = [['heart', 'heartRateBpm'], ['spo2', 'spo2Percent'], ['temperature', 'temperatureC']];
function demoSnapshot() {
  const latest = demoMetrics.map(([, name]) => state.readings.find(item => item.metric === name)).filter(Boolean);
  return { readingId: JSON.stringify(latest.map(item => item.readingId)), ambulanceId: state.ambulanceId,
    observedAt: latest.map(item => item.observedAt).sort().at(-1),
    metrics: Object.fromEntries(latest.map(item => [item.metric, item.value])),
    source: { type: latest.length && latest.every(item => item.source?.simulated === true) ? 'simulation' : latest.length && latest.every(item => item.source?.type === 'ble' && item.source?.simulated === false) ? 'device' : 'mixed' } };
}
function markPredictionsUnavailable(message) {
  state.predictionObservedAt = null;
  state.predictionInputType = null;
  resetAlertStates();
  $('#predictionStatus').textContent = message;
  setOverallUnavailable(message);
  for (const [prefix] of demoMetrics) renderPrediction(prefix, null, {});
}
function renderChanges() {
  for (const [prefix, name] of demoMetrics) {
    const current = state.readings.find(item => item.metric === name);
    const previous = state.readings.find(item => item.metric === name && item.readingId !== current?.readingId && Date.parse(item.observedAt) < Date.parse(current.observedAt) && Date.parse(current.observedAt) - Date.parse(item.observedAt) <= 60000);
    const target = $(`#${prefix}Change`);
    if (current?.source?.simulated !== true || previous?.source?.simulated !== true) { target.textContent = 'Previous demo observation unavailable'; continue; }
    const difference = current.value - previous.value;
    const unit = name === 'spo2Percent' ? 'percentage points' : metricUnits[name];
    target.textContent = difference === 0 ? `No change since ${dateTime(previous.observedAt)}` : `${difference < 0 ? 'Fell' : 'Rose'} by ${Number(Math.abs(difference).toFixed(2))} ${unit} since ${dateTime(previous.observedAt)}`;
  }
}
async function updateDemoPredictions() {
  if (state.example) return;
  renderChanges();
  const reading = demoSnapshot();
  if (state.activeInputType !== reading.source.type) {
    state.activeInputType = reading.source.type;
    state.predictionGeneration++;
    state.predictionSignature = null;
    state.predictionRetryAt = 0;
    markPredictionsUnavailable('Waiting for model results for the current source.');
  }
  if (!state.readings.length || reading.source.type === 'mixed') {
    state.predictionGeneration++;
    state.predictionSignature = null;
    markPredictionsUnavailable('Waiting for observations from a consistent source.'); return;
  }
  const inputType = reading.source.type === 'device' ? 'real-sensor' : 'simulated';
  if (state.predictionInputType && state.predictionInputType !== inputType) {
    state.predictionGeneration++;
    state.predictionSignature = null;
    markPredictionsUnavailable('Waiting for model results for the current source.');
  }
  const latest = demoMetrics.map(([, name]) => state.readings.find(item => item.metric === name));
  if (latest.some(item => !item || !isFresh(item.observedAt))) {
    state.predictionGeneration++;
    state.predictionSignature = null;
    markPredictionsUnavailable('Waiting for fresh observations for all three vitals.');
    return;
  }
  const signature = JSON.stringify([state.ambulanceId, state.trip?.tripId, reading.readingId]);
  if (signature === state.predictionSignature || state.predictionInFlight || Date.now() < state.predictionRetryAt) return;
  state.predictionSignature = signature;
  state.predictionInFlight = true;
  const generation = state.predictionGeneration;
  try {
    const result = await request(`/api/ambulances/${encodeURIComponent(state.ambulanceId)}/prediction`, { signal: AbortSignal.timeout(5000) });
    if (generation !== state.predictionGeneration || state.example) return;
    if (result.status !== 'available') { state.predictionRetryAt = Date.now() + 5000; state.predictionSignature = null; markPredictionsUnavailable(result.reason ?? 'Prediction unavailable.'); return; }
    const matched = demoMetrics.map(([, name]) => state.readings.find(item => item.metric === name && item.readingId === result.observationIds?.[name]));
    const responseType = result.inputType ?? 'simulated';
    if (result.tripId !== state.trip?.tripId || responseType !== inputType || matched.some((item, i) => {
      if (!item || !isFresh(item.observedAt)) return true;
      if (inputType === 'simulated') return item.source?.simulated !== true;
      const source = result.sourcesByMetric?.[demoMetrics[i][1]];
      return item.source?.type !== 'ble' || item.source?.simulated !== false || source?.type !== 'ble' || source?.simulated !== false;
    })) return;
    state.predictionObservedAt = matched.map(item => item.observedAt);
    state.predictionInputType = inputType;
    const predictedReading = { source: { type: reading.source.type }, metrics: Object.fromEntries(matched.map(item => [item.metric, item.value])), observedAt: matched.map(item => item.observedAt).sort().at(-1) };
    for (const [prefix, name] of demoMetrics) renderPrediction(prefix, result.predictions?.[predictionKeys[prefix]], { ...result, inputType, observedAt: result.observedAtByMetric?.[name] });
    renderOverall(result.predictions, predictedReading);
    updateAlertPopup(result.predictions, predictedReading);
    $('#predictionStatus').textContent = inputType === 'real-sensor' ? 'Experimental output for real sensor readings. Not a clinical assessment.' : 'App-demo output for simulated readings. Not a clinical assessment.';
  } catch {
    if (generation === state.predictionGeneration && !state.example) { state.predictionRetryAt = Date.now() + 5000; state.predictionSignature = null; markPredictionsUnavailable('Prediction unavailable. Retrying shortly.'); }
  } finally {
    state.predictionInFlight = false;
    if (generation !== state.predictionGeneration || signature !== JSON.stringify([state.ambulanceId, state.trip?.tripId, demoSnapshot().readingId])) updateDemoPredictions();
  }
}
$('#alertPopupClose').addEventListener('click', dismissAlertPopup);
$('#refreshButton').addEventListener('click', loadDashboard); $('#ambulanceSelect').addEventListener('change', (event) => { state.ambulanceId = event.target.value; state.trip = null; state.locationRevision++; state.observationRevision++; renderLocation(null); setObservations([]); loadDashboard(); });
$('#findAmbulance').addEventListener('submit', (event) => { event.preventDefault(); state.ambulanceId = $('#ambulanceIdInput').value.trim(); if (!state.ambulanceId) return; state.trip = null; state.locationRevision++; state.observationRevision++; renderLocation(null); setObservations([]); loadDashboard(); });
function showPage(moveFocus = false) {
  const readings = ['#readings', '#timeline'].includes(window.location.hash);
  $('#commandPage').hidden = readings;
  $('#readingsPage').hidden = !readings;
  const title = readings ? 'Recent readings' : 'Command centre';
  document.title = title + ' | Smart Ambulance';
  $('#pageTitle').textContent = title;
  const activeLink = readings ? '#readingsLink' : '#commandLink';
  const inactiveLink = readings ? '#commandLink' : '#readingsLink';
  $(activeLink).setAttribute('aria-current', 'page');
  $(inactiveLink).removeAttribute('aria-current');
  if (!readings) drawChart(state.readings);
  if (moveFocus) $('#pageTitle').focus();
}
window.addEventListener('hashchange', () => showPage(true));
window.addEventListener('resize', () => drawChart(state.readings));
showPage();
loadDashboard(); state.polling = setInterval(loadDashboard, 30000);
setInterval(() => {
  if (state.location) renderLocation(state.location);
  renderLatest();
  if (state.predictionObservedAt?.some(time => !isFresh(time))) markPredictionsUnavailable('Model results are stale. Waiting for fresh observations.');
  if (state.trip?.status === 'active' && !state.predictionInFlight && state.predictionSignature === null) updateDemoPredictions();
}, 1000);
