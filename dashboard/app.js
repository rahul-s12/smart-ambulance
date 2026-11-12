const $ = (selector) => document.querySelector(selector);
const state = { ambulanceId: null, readings: [], location: null, trip: null, stream: null, polling: null, generation: 0, locationRevision: 0, observationRevision: 0 };
const metric = (name, value, suffix = '') => { $(name).textContent = value == null ? '—' : `${value}${suffix}`; };
const dateTime = (value) => new Intl.DateTimeFormat(undefined, { hour: '2-digit', minute: '2-digit', second: '2-digit' }).format(new Date(value));

function setConnection(kind, message) {
  $('#statusDot').className = `status-dot ${kind}`;
  $('#connectionText').textContent = message;
}
function drawChart(readings) {
  const canvas = $('#trendChart'); const context = canvas.getContext('2d'); const ratio = devicePixelRatio || 1;
  const width = canvas.clientWidth; const height = canvas.clientHeight; canvas.width = width * ratio; canvas.height = height * ratio; context.scale(ratio, ratio); context.clearRect(0, 0, width, height);
  const ordered = [...readings].reverse(); const left = 42, right = 20, top = 20, bottom = 30;
  context.strokeStyle = 'rgba(214,232,255,.12)'; context.lineWidth = 1;
  for (let line = 0; line < 4; line += 1) { const y = top + (height - top - bottom) * line / 3; context.beginPath(); context.moveTo(left, y); context.lineTo(width - right, y); context.stroke(); }
  if (!ordered.length) { context.fillStyle = '#98a9cd'; context.font = '13px system-ui'; context.fillText('Awaiting telemetry from cloud…', left, height / 2); return; }
  const drawSeries = (key, color, min, max) => { context.strokeStyle = color; context.lineWidth = 2.5; context.lineJoin = 'round'; context.beginPath(); let count = 0; ordered.forEach((reading, index) => { if (reading.metric !== key) return; const x = left + (width-left-right) * (ordered.length === 1 ? .5 : index/(ordered.length-1)); const y = top + (height-top-bottom) * (1 - (reading.value-min)/(max-min)); count++ ? context.lineTo(x,y) : context.moveTo(x,y); }); context.stroke(); };
  drawSeries('heartRateBpm', '#ff786b', 50, 120); drawSeries('spo2Percent', '#6bb6ff', 90, 100); drawSeries('temperatureC', '#ffd166', 35, 39);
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
const sourceName = (reading) => reading.source?.simulated === true ? 'ESP32 · simulated' : reading.source?.simulated === false ? 'ESP32 · device' : 'ESP32 · source unknown';
const formatObservation = (reading) => `${reading.metric === 'temperatureC' ? reading.value.toFixed(1) : reading.value} ${metricUnits[reading.metric] ?? ''}`;
function renderLatest() {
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
  state.readings = observations.filter((item) => item.ambulanceId === state.ambulanceId && item.tripId === state.trip?.tripId && item.source?.type === 'ble' && Object.hasOwn(metricNames, item.metric) && Number.isFinite(item.value) && Number.isFinite(Date.parse(item.observedAt)))
    .sort((a, b) => Date.parse(b.observedAt) - Date.parse(a.observedAt) || String(b.readingId).localeCompare(String(a.readingId))).slice(0, 100);
  renderLatest(); renderReadings(state.readings);
}
async function request(path) { const response = await fetch(path); if (!response.ok) throw new Error(`Cloud request failed (${response.status})`); return response.json(); }
async function loadDashboard() {
  const generation = ++state.generation;
  try {
    setConnection('', 'Connecting to cloud…'); const health = await request('/health'); $('#storageLabel').textContent = health.storage === 'mongodb' ? 'MongoDB cloud connected' : 'Memory fallback active';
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
    setConnection('online', health.storage === 'mongodb' ? 'Cloud connected' : 'Cloud connected — temporary storage'); connectStream();
  } catch (error) { if (generation !== state.generation) return; setConnection('offline', 'Cloud backend unavailable'); $('#storageLabel').textContent = 'Connection unavailable'; $('#lastUpdated').textContent = error.message; }
}
function connectStream() {
  state.stream?.close(); if (!state.ambulanceId) return; state.stream = new EventSource('/api/stream');
  state.stream.addEventListener('device-observation', (event) => { const reading = JSON.parse(event.data); if (reading.ambulanceId !== state.ambulanceId || state.trip?.status !== 'active' || reading.tripId !== state.trip.tripId) return; state.observationRevision++; setObservations([reading, ...state.readings.filter((item) => item.readingId !== reading.readingId)]); setConnection('online', 'Live cloud feed'); });
  state.stream.addEventListener('trip', (event) => { const trip = JSON.parse(event.data); if (trip.ambulanceId !== state.ambulanceId) return; state.locationRevision++; state.observationRevision++; state.trip = trip; renderLocation(null); setObservations([]); });
  state.stream.addEventListener('location', (event) => { const location = JSON.parse(event.data); if (location.ambulanceId !== state.ambulanceId || state.trip?.status !== 'active' || location.tripId !== state.trip.tripId) return; state.locationRevision++; renderLocation(location); });
  state.stream.onerror = () => { setConnection('offline', 'Live feed interrupted — retrying'); };
}
$('#refreshButton').addEventListener('click', loadDashboard); $('#ambulanceSelect').addEventListener('change', (event) => { state.ambulanceId = event.target.value; state.trip = null; state.locationRevision++; state.observationRevision++; renderLocation(null); setObservations([]); loadDashboard(); });
$('#findAmbulance').addEventListener('submit', (event) => { event.preventDefault(); state.ambulanceId = $('#ambulanceIdInput').value.trim(); if (!state.ambulanceId) return; state.trip = null; state.locationRevision++; state.observationRevision++; renderLocation(null); setObservations([]); loadDashboard(); });
window.addEventListener('resize', () => drawChart(state.readings));
loadDashboard(); state.polling = setInterval(loadDashboard, 30000);
setInterval(() => { if (state.location) renderLocation(state.location); renderLatest(); }, 10000);
