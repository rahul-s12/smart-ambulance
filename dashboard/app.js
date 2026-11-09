const $ = (selector) => document.querySelector(selector);
const state = { ambulanceId: null, readings: [], location: null, trip: null, stream: null, polling: null, generation: 0, locationRevision: 0 };
const metric = (name, value, suffix = '') => { $(name).textContent = value == null ? '—' : `${value}${suffix}`; };
const dateTime = (value) => new Intl.DateTimeFormat(undefined, { hour: '2-digit', minute: '2-digit', second: '2-digit' }).format(new Date(value));

function setConnection(kind, message) {
  $('#statusDot').className = `status-dot ${kind}`;
  $('#connectionText').textContent = message;
}
function assessment(name, value, warning) { $(name).textContent = value == null ? 'Awaiting reading' : warning ? 'Review required' : 'Within test range'; }
function drawChart(readings) {
  const canvas = $('#trendChart'); const context = canvas.getContext('2d'); const ratio = devicePixelRatio || 1;
  const width = canvas.clientWidth; const height = canvas.clientHeight; canvas.width = width * ratio; canvas.height = height * ratio; context.scale(ratio, ratio); context.clearRect(0, 0, width, height);
  const ordered = [...readings].reverse(); const left = 42, right = 20, top = 20, bottom = 30;
  context.strokeStyle = 'rgba(214,232,255,.12)'; context.lineWidth = 1;
  for (let line = 0; line < 4; line += 1) { const y = top + (height - top - bottom) * line / 3; context.beginPath(); context.moveTo(left, y); context.lineTo(width - right, y); context.stroke(); }
  if (!ordered.length) { context.fillStyle = '#98a9cd'; context.font = '13px system-ui'; context.fillText('Awaiting telemetry from cloud…', left, height / 2); return; }
  const drawSeries = (key, color, min, max) => { context.strokeStyle = color; context.lineWidth = 2.5; context.lineJoin = 'round'; context.beginPath(); ordered.forEach((reading, index) => { const x = left + (width-left-right) * (ordered.length === 1 ? .5 : index/(ordered.length-1)); const value = reading.metrics[key]; const y = top + (height-top-bottom) * (1 - (value-min)/(max-min)); index ? context.lineTo(x,y) : context.moveTo(x,y); }); context.stroke(); };
  drawSeries('heartRateBpm', '#ff786b', 50, 120); drawSeries('spo2Percent', '#6bb6ff', 90, 100); drawSeries('temperatureC', '#ffd166', 35, 39);
}
function renderReadings(readings) {
  const body = $('#readingsBody'); body.replaceChildren();
  if (!readings.length) { body.innerHTML = '<tr><td colspan="5" class="empty">No readings found for this ambulance.</td></tr>'; drawChart([]); return; }
  const template = $('#rowTemplate');
  readings.slice(0, 8).forEach((reading) => { const fragment = template.content.cloneNode(true); fragment.querySelector('.reading-time').textContent = dateTime(reading.observedAt); fragment.querySelector('.reading-heart').textContent = `${reading.metrics.heartRateBpm} BPM`; fragment.querySelector('.reading-spo2').textContent = `${reading.metrics.spo2Percent}%`; fragment.querySelector('.reading-temperature').textContent = `${reading.metrics.temperatureC.toFixed(1)} °C`; fragment.querySelector('.reading-source').textContent = reading.source?.type ?? 'unknown'; body.append(fragment); });
  drawChart(readings); $('#trendWindow').textContent = `${readings.length} latest readings`;
}
function renderLatest(reading) {
  if (!reading) {
    $('#unitName').textContent = state.ambulanceId ?? '—'; $('#sourceLabel').textContent = 'No telemetry';
    for (const selector of ['#heartRate', '#spo2', '#temperature']) metric(selector, null);
    for (const selector of ['#heartStatus', '#spo2Status', '#temperatureStatus']) assessment(selector, null, false);
    $('#lastUpdated').textContent = 'No telemetry received'; return;
  }
  const { metrics } = reading; $('#unitName').textContent = reading.ambulanceId; $('#sourceLabel').textContent = reading.source?.label ?? reading.source?.type ?? 'Unknown';
  metric('#heartRate', metrics.heartRateBpm); metric('#spo2', metrics.spo2Percent); metric('#temperature', metrics.temperatureC?.toFixed(1));
  assessment('#heartStatus', metrics.heartRateBpm, metrics.heartRateBpm < 60 || metrics.heartRateBpm > 100); assessment('#spo2Status', metrics.spo2Percent, metrics.spo2Percent < 95); assessment('#temperatureStatus', metrics.temperatureC, metrics.temperatureC >= 38 || metrics.temperatureC < 36);
  $('#lastUpdated').textContent = `Received ${dateTime(reading.observedAt)}`;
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
    const [latest, history, locationResult] = await Promise.all([request(`/api/ambulances/${encodeURIComponent(id)}/latest`), request(`/api/ambulances/${encodeURIComponent(id)}/readings?limit=30`), request(`/api/ambulances/${encodeURIComponent(id)}/location`).then((result) => ({ result })).catch((error) => ({ error }))]);
    if (generation !== state.generation || id !== state.ambulanceId) return;
    if (revision === state.locationRevision) {
      state.trip = locationResult.result?.trip ?? null;
      renderLocation(state.trip?.status === 'active' && locationResult.result?.location?.tripId === state.trip.tripId ? locationResult.result.location : null);
      if (locationResult.error) $('#locationDetails').textContent = 'Location endpoint unavailable. Check the cloud backend version.';
    }
    state.readings = history.readings ?? []; renderLatest(latest.reading); renderReadings(state.readings); setConnection('online', health.storage === 'mongodb' ? 'Cloud connected' : 'Cloud connected — temporary storage'); connectStream();
  } catch (error) { if (generation !== state.generation) return; setConnection('offline', 'Cloud backend unavailable'); $('#storageLabel').textContent = 'Connection unavailable'; $('#lastUpdated').textContent = error.message; renderReadings([]); }
}
function connectStream() {
  state.stream?.close(); if (!state.ambulanceId) return; state.stream = new EventSource('/api/stream');
  state.stream.addEventListener('telemetry', (event) => { const reading = JSON.parse(event.data); if (reading.ambulanceId !== state.ambulanceId) return; state.readings = [reading, ...state.readings.filter((item) => item.readingId !== reading.readingId)].slice(0,30); renderLatest(reading); renderReadings(state.readings); setConnection('online', 'Live cloud feed'); });
  state.stream.addEventListener('trip', (event) => { const trip = JSON.parse(event.data); if (trip.ambulanceId !== state.ambulanceId) return; state.locationRevision++; state.trip = trip; renderLocation(null); });
  state.stream.addEventListener('location', (event) => { const location = JSON.parse(event.data); if (location.ambulanceId !== state.ambulanceId || state.trip?.status !== 'active' || location.tripId !== state.trip.tripId) return; state.locationRevision++; renderLocation(location); });
  state.stream.onerror = () => { setConnection('offline', 'Live feed interrupted — retrying'); };
}
$('#refreshButton').addEventListener('click', loadDashboard); $('#ambulanceSelect').addEventListener('change', (event) => { state.ambulanceId = event.target.value; state.trip = null; state.locationRevision++; renderLocation(null); renderLatest(null); loadDashboard(); });
$('#findAmbulance').addEventListener('submit', (event) => { event.preventDefault(); state.ambulanceId = $('#ambulanceIdInput').value.trim(); if (!state.ambulanceId) return; state.trip = null; state.locationRevision++; renderLocation(null); renderLatest(null); loadDashboard(); });
window.addEventListener('resize', () => drawChart(state.readings));
loadDashboard(); state.polling = setInterval(loadDashboard, 30000);
setInterval(() => { if (state.location) renderLocation(state.location); }, 10000);
