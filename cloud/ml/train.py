"""Select efficient simulation classifiers using training-only validation."""
import argparse
import json
import statistics
import time
from pathlib import Path

import joblib
import pandas as pd
from sklearn.ensemble import GradientBoostingClassifier, RandomForestClassifier
from sklearn.impute import SimpleImputer
from sklearn.linear_model import LogisticRegression
from sklearn.metrics import classification_report, roc_auc_score
from sklearn.model_selection import RandomizedSearchCV, StratifiedKFold, train_test_split
from sklearn.pipeline import Pipeline
from sklearn.preprocessing import StandardScaler
from xgboost import XGBClassifier

TARGETS = {
    'heart_rate': ('Heart Rate (bpm)', 'heartRateBpm', 'Heart Rate Alert'),
    'spo2': ('SpO2 Level (%)', 'spo2Percent', 'SpO2 Level Alert'),
    'temperature': ('Body Temperature (�C)', 'temperatureC', 'Temperature Alert'),
}
SEED = 42
TOLERANCE = .002  # Maximum difference from the best cross-validation macro-F1.


def candidates():
    return {
        'Logistic Regression': (LogisticRegression(max_iter=2000, random_state=SEED), {'model__C': [.1, 1, 10, 100, 1000]}),
        'Random Forest': (RandomForestClassifier(random_state=SEED, n_jobs=1), {'model__n_estimators': [50, 100], 'model__max_depth': [3, 5, 10], 'model__min_samples_leaf': [1, 3]}),
        'Gradient Boosting': (GradientBoostingClassifier(random_state=SEED), {'model__n_estimators': [50, 100, 150], 'model__max_depth': [1, 2, 3], 'model__learning_rate': [.05, .1, .2]}),
        'XGBoost': (XGBClassifier(random_state=SEED, n_jobs=1, eval_metric='logloss'), {'model__n_estimators': [50, 100, 150], 'model__max_depth': [2, 3, 5], 'model__learning_rate': [.05, .1, .2]}),
    }


def inference_ms(estimator, row, repeats=40):
    for _ in range(5):
        estimator.predict(row)
    samples = []
    for _ in range(repeats):
        start = time.perf_counter()
        estimator.predict(row)
        samples.append((time.perf_counter() - start) * 1000)
    return statistics.median(samples)


def train(path, output):
    data = pd.read_excel(path)
    output.mkdir(parents=True, exist_ok=True)
    reports, comparisons = {}, {}
    for name, (column, field, label) in TARGETS.items():
        if column not in data and name == 'temperature':
            matches = [c for c in data.columns if str(c).startswith('Body Temperature')]
            if len(matches) == 1:
                column = matches[0]
        rows = data.loc[data[label].notna(), [column, label]].copy()
        rows[column] = pd.to_numeric(rows[column], errors='coerce')
        rows = rows.rename(columns={column: field})
        labels = sorted(rows[label].astype(str).unique().tolist())
        if len(labels) != 2 or 'Normal' not in labels:
            raise ValueError(f'{label} requires Normal and one abnormal class; got {labels}')
        positive = next(value for value in labels if value != 'Normal')
        y = (rows[label].astype(str) == positive).astype(int)
        X_train, X_test, y_train, y_test = train_test_split(rows[[field]], y, test_size=.2, random_state=SEED, stratify=y)
        if len(X_train) > 12000:
            X_tune, _, y_tune, _ = train_test_split(X_train, y_train, train_size=12000, random_state=SEED, stratify=y_train)
        else:
            X_tune, y_tune = X_train, y_train
        ranked = []
        for model_name, (estimator, params) in candidates().items():
            pipeline = Pipeline([('impute', SimpleImputer(strategy='median')), ('scale', StandardScaler()), ('model', estimator)])
            search = RandomizedSearchCV(pipeline, params, n_iter=3, scoring='f1_macro', cv=StratifiedKFold(3, shuffle=True, random_state=SEED), random_state=SEED, n_jobs=1, error_score='raise')
            search.fit(X_tune, y_tune)
            latency = inference_ms(search.best_estimator_, X_tune.iloc[[0]])
            ranked.append({'model': model_name, 'cv_macro_f1': search.best_score_, 'median_single_prediction_ms': latency, 'best_params': search.best_params_})
            print(f'{name}: {model_name}: CV F1={search.best_score_:.5f}, median={latency:.4f} ms', flush=True)
        best_cv = max(row['cv_macro_f1'] for row in ranked)
        selected = min((row for row in ranked if row['cv_macro_f1'] >= best_cv - TOLERANCE), key=lambda row: (row['median_single_prediction_ms'], row['model']))
        estimator = candidates()[selected['model']][0]
        model = Pipeline([('impute', SimpleImputer(strategy='median')), ('scale', StandardScaler()), ('model', estimator)]).set_params(**selected['best_params'])
        model.fit(X_train, y_train)
        pred, probability = model.predict(X_test), model.predict_proba(X_test)[:, 1]
        report = classification_report(y_test, pred, target_names=['Normal', positive], output_dict=True, zero_division=0)
        auc = roc_auc_score(y_test, probability)
        reports[name] = {'model_name': selected['model'], 'positive_label': positive, 'test_rows': len(y_test), 'roc_auc': auc, 'report': report, 'best_params': selected['best_params'], 'selection_cv_macro_f1': selected['cv_macro_f1'], 'selection_median_single_prediction_ms': selected['median_single_prediction_ms']}
        comparisons[name] = {'selection_rule': 'fastest median single-row prediction within 0.002 macro-F1 of best cross-validation score', 'tuning_rows': len(X_tune), 'selected': selected['model'], 'candidates': ranked}
        print(f'SELECTED {name}: {selected["model"]}; test accuracy={report["accuracy"]:.4f}; test AUC={auc:.4f}', flush=True)
        joblib.dump(model, output / f'{name}.joblib')
    (output / 'evaluation.json').write_text(json.dumps(reports, indent=2), encoding='utf-8')
    (output / 'model_comparison.json').write_text(json.dumps(comparisons, indent=2), encoding='utf-8')


if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('workbook', type=Path)
    parser.add_argument('--output', type=Path, default=Path(__file__).parent / 'models')
    args = parser.parse_args()
    train(args.workbook, args.output)
