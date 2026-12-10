"""Research-only model service. Real sensor inputs require explicit opt-in."""
import json
import os
from numbers import Integral
from datetime import datetime, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

import joblib
import pandas as pd

MODEL_DIR = Path(os.environ.get('MODEL_DIR', Path(__file__).parent / 'models'))
TARGETS = {'heartRateBpm': 'heart_rate', 'spo2Percent': 'spo2', 'temperatureC': 'temperature'}


def predict_reading(reading, models, evaluations=None):
    source = reading.get('source', {}).get('type')
    if source != 'simulation' and not (source == 'device' and os.environ.get('EXPERIMENTAL_REAL_SENSOR_ML') == 'true'):
        raise ValueError('Unsupported source or experimental real-sensor mode disabled.')
    result = {}
    for metric, name in TARGETS.items():
        value = reading.get('metrics', {}).get(metric)
        model = models.get(name)
        if isinstance(value, bool) or not isinstance(value, (int, float)) or not __import__('math').isfinite(value) or model is None:
            result[name] = {'status': 'unavailable'}
            continue
        row = pd.DataFrame({metric: [value]})
        evaluation = (evaluations or {}).get(name, {})
        positive = evaluation.get('positive_label')
        raw_label = model.predict(row)[0]
        if isinstance(raw_label, Integral):
            if not positive or int(raw_label) not in (0, 1):
                result[name] = {'status': 'unavailable'}
                continue
            label = positive if int(raw_label) == 1 else 'Normal'
        else:
            label = str(raw_label)
        result[name] = {'status': 'available', 'label': label}
        report = evaluation.get('report', {})
        positive_report = report.get(positive, {})
        if positive and isinstance(positive_report, dict):
            result[name]['evaluation'] = {
                'modelName': evaluation.get('model_name'),
                'positiveLabel': positive, 'testRows': evaluation.get('test_rows'),
                'accuracy': report.get('accuracy'), 'rocAuc': evaluation.get('roc_auc'),
                'precision': positive_report.get('precision'), 'recall': positive_report.get('recall'),
                'f1': positive_report.get('f1-score'),
            }
    return {'readingId': reading.get('readingId'), 'observedAt': reading.get('observedAt'), 'processedAt': datetime.now(timezone.utc).isoformat(), 'source': source, 'purpose': 'experimental research demonstration only; not a clinical assessment', 'predictions': result}


def main():
    models = {}
    evaluations = {}
    evaluation_path = MODEL_DIR / 'evaluation.json'
    if evaluation_path.exists():
        try:
            evaluations = json.loads(evaluation_path.read_text(encoding='utf-8'))
        except (ValueError, OSError):
            print('Evaluation data could not be loaded; predictions will omit metrics.', flush=True)
    for name in TARGETS.values():
        path = MODEL_DIR / f'{name}.joblib'
        if path.exists():
            models[name] = joblib.load(path)  # Load only trusted, locally trained files.

    class Handler(BaseHTTPRequestHandler):
        def do_GET(self):
            if self.path != '/health':
                self.send_error(404)
                return
            missing = sorted(set(TARGETS.values()) - set(models))
            body = json.dumps({'status': 'ready' if not missing else 'unavailable',
                               'loadedModels': sorted(models), 'missingModels': missing,
                               'purpose': 'research demonstration only'}).encode()
            self.send_response(200 if not missing else 503)
            self.send_header('Content-Type', 'application/json')
            self.send_header('Content-Length', str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def do_POST(self):
            if self.path != '/predict':
                self.send_error(404)
                return
            try:
                length = int(self.headers.get('Content-Length', 0))
                if not 0 < length <= 65536:
                    raise ValueError('Invalid request size.')
                result = predict_reading(json.loads(self.rfile.read(length)), models, evaluations)
                body = json.dumps(result, allow_nan=False).encode()
            except (ValueError, TypeError, AttributeError, json.JSONDecodeError):
                self.send_error(400, 'Invalid reading or disabled source')
                return
            self.send_response(200)
            self.send_header('Content-Type', 'application/json')
            self.send_header('Content-Length', str(len(body)))
            self.end_headers()
            self.wfile.write(body)

    port = int(os.environ.get('MODEL_PORT', '8001'))
    print(f'Simulation model service on http://127.0.0.1:{port}; loaded: {list(models)}', flush=True)
    ThreadingHTTPServer(('127.0.0.1', port), Handler).serve_forever()


if __name__ == '__main__':
    main()
