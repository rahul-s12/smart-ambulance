import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as path;
import 'package:sqflite/sqflite.dart';

class TelemetryRejectedException implements Exception {
  const TelemetryRejectedException(this.message);
  final String message;
}

abstract interface class ObservationStore {
  Future<void> add(Map<String, Object?> observation);
  Future<Map<String, Object?>?> first();
  Future<List<Map<String, Object?>>> batch(int limit);
  Future<void> remove(String id);
  Future<int> count();
}

class SqliteObservationStore implements ObservationStore {
  Future<Database>? _database;
  Future<Database> get database => _database ??= _open();
  Future<Database> _open() async => openDatabase(
    path.join(await getDatabasesPath(), 'telemetry_queue.db'), version: 1,
    onCreate: (db, version) => db.execute('CREATE TABLE pending (id TEXT PRIMARY KEY, payload TEXT NOT NULL, position INTEGER NOT NULL)'),
  );
  @override
  Future<void> add(Map<String, Object?> observation) async {
    final db = await database;
    await db.transaction((tx) async {
      final result = await tx.rawQuery('SELECT COALESCE(MAX(position), 0) + 1 AS next FROM pending');
      await tx.insert('pending', {'id': observation['readingId'], 'payload': jsonEncode(observation), 'position': result.first['next']});
    });
  }
  @override
  Future<Map<String, Object?>?> first() async {
    final rows = await (await database).query('pending', orderBy: 'position ASC', limit: 1);
    return rows.isEmpty ? null : Map<String, Object?>.from(jsonDecode(rows.first['payload'] as String) as Map);
  }
  @override
  Future<List<Map<String, Object?>>> batch(int limit) async {
    final db = await database;
    final oldest = await db.query('pending', orderBy: 'position ASC', limit: 1);
    if (oldest.isEmpty) return [];
    final newest = await db.query('pending', where: 'id != ?', whereArgs: [oldest.first['id']], orderBy: 'position DESC', limit: limit - 1);
    return [...oldest, ...newest].map((row) => Map<String, Object?>.from(jsonDecode(row['payload'] as String) as Map)).toList();
  }
  @override
  Future<void> remove(String id) async { await (await database).delete('pending', where: 'id = ?', whereArgs: [id]); }
  @override
  Future<int> count() async => Sqflite.firstIntValue(await (await database).rawQuery('SELECT COUNT(*) FROM pending'))!;
}

abstract interface class ObservationSender {
  Future<void> send(Map<String, Object?> observation);
  void close() {}
}

class CloudObservationSender implements ObservationSender {
  CloudObservationSender({required this.baseUrl, required this.token, HttpClient? client}) : _client = client ?? HttpClient();
  final String baseUrl, token;
  final HttpClient _client;
  @override
  void close() { _client.close(force: true); }
  @override
  Future<void> send(Map<String, Object?> observation) async {
    if (baseUrl.trim().isEmpty || token.isEmpty) throw StateError('Cloud URL or telemetry token is not configured.');
    final uri = Uri.parse('${baseUrl.trim().replaceFirst(RegExp(r'/+$'), '')}/api/device-observations');
    final request = await _client.postUrl(uri).timeout(const Duration(seconds: 10));
    request.headers.contentType = ContentType.json;
    request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
    request.write(jsonEncode(observation));
    final response = await request.close().timeout(const Duration(seconds: 10));
    final body = await utf8.decoder.bind(response).join().timeout(const Duration(seconds: 10));
    if (response.statusCode != 200 && response.statusCode != 201) throw HttpException('Telemetry rejected (HTTP ${response.statusCode})', uri: uri);
    final ack = jsonDecode(body);
    if (ack is! Map || ack['accepted'] != true || ack['durable'] != true || ack['readingId'] != observation['readingId']) {
      throw const FormatException('Missing durable acknowledgement');
    }
  }
}

class TelemetryQueue extends ChangeNotifier {
  TelemetryQueue(this._store, this._sender);
  final ObservationStore _store;
  final ObservationSender _sender;
  final _random = Random.secure();
  Future<void> _writes = Future.value();
  bool _draining = false, _disposed = false, _retryWaiting = false, _drainRequested = false, _blocked = false;
  Timer? _retry;
  int pending = 0;
  String? _retryDetail;
  String status = 'Telemetry queue starting…';

  void _notify() { if (!_disposed) notifyListeners(); }
  Future<void> initialize() async {
    try {
      pending = await _store.count();
      status = pending == 0 ? 'Telemetry queue ready.' : '$pending telemetry readings pending.';
      _notify();
      unawaited(_drain());
    } catch (_) { status = 'Telemetry storage unavailable. Readings cannot be queued.'; _notify(); }
  }

  String _newId() => List.generate(16, (_) => _random.nextInt(256).toRadixString(16).padLeft(2, '0')).join();

  void record({required String ambulanceId, required String tripId, required String deviceId, required String metric, required double value, required String unit, required DateTime observedAt}) {
    final observation = <String, Object?>{
      'schemaVersion': 1, 'readingId': _newId(), 'ambulanceId': ambulanceId.trim(), 'tripId': tripId,
      'deviceId': deviceId, 'observedAt': DateTime.fromMillisecondsSinceEpoch(observedAt.millisecondsSinceEpoch, isUtc: true).toIso8601String(),
      'metric': metric, 'value': value, 'unit': unit, 'source': {'type': 'ble', 'simulated': true},
    };
    _writes = _writes.then((_) async {
      await _store.add(observation);
      pending = await _store.count();
      if (!_blocked) status = _retryWaiting ? 'Telemetry pending ($pending). ${_retryDetail ?? 'Connection unavailable.'} Retrying.' : '$pending telemetry readings pending.';
      _notify();
      if (!_disposed) unawaited(_drain());
    }).catchError((Object _) {
      status = 'Could not save a telemetry reading on this phone.';
      _notify();
    });
  }

  Future<void> _drain() async {
    if (_disposed || _retryWaiting || _blocked) return;
    if (_draining) { _drainRequested = true; return; }
    _draining = true;
    try {
      while (!_disposed) {
        final items = await _store.batch(6);
        if (items.isEmpty) break;
        final outcomes = await Future.wait(items.map((item) async {
          try {
            await _sender.send(item);
            await _store.remove(item['readingId'] as String);
            return null;
          } catch (error) { return error; }
        }));
        pending = await _store.count();
        final failures = outcomes.whereType<Object>().toList();
        if (failures.isNotEmpty) {
          final rejected = failures.whereType<TelemetryRejectedException>();
          if (rejected.isNotEmpty) throw rejected.first;
          throw failures.first;
        }
        status = pending == 0 ? 'Telemetry uploaded.' : '$pending telemetry readings pending.';
        _notify();
      }
    } on TelemetryRejectedException catch (error) {
      _blocked = true;
      status = 'Telemetry rejected; $pending retained. ${error.message}';
      _notify();
    } catch (error) {
      if (!_disposed) {
        final detail = error is TimeoutException ? 'No cloud acknowledgement.' : error is StateError ? error.message : 'Connection, broker or cloud storage unavailable.';
        _retryDetail = detail;
        status = 'Telemetry pending ($pending). $detail Retrying.';
        _notify();
        _retry?.cancel();
        _retryWaiting = true;
        _retry = Timer(const Duration(seconds: 15), () { _retryWaiting = false; unawaited(_drain()); });
      }
    } finally {
      _draining = false;
      if (_drainRequested && !_disposed && !_retryWaiting) { _drainRequested = false; unawaited(_drain()); }
    }
  }

  @override
  void dispose() { _disposed = true; _retry?.cancel(); _sender.close(); super.dispose(); }
}
