import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:mqtt_client/mqtt_client.dart';
import 'package:mqtt_client/mqtt_server_client.dart';

import 'telemetry_queue.dart';

/// Uses MQTT QoS 1 for transport and a separate cloud storage acknowledgement.
class MqttObservationSender implements ObservationSender {
  MqttObservationSender({required this.url, required this.username, required this.password, required this.gatewayId, MqttServerClient Function(String, String, int)? clientFactory}) : _clientFactory = clientFactory ?? MqttServerClient.withPort;
  final String url, username, password, gatewayId;
  final MqttServerClient Function(String, String, int) _clientFactory;
  MqttServerClient? _client;
  Zone? _clientZone;
  Future<void>? _connecting;
  StreamSubscription<List<MqttReceivedMessage<MqttMessage>>>? _updates;
  Completer<void>? _subscribed;
  final _acks = <String, Completer<Map<String, dynamic>>>{};
  bool _closed = false;
  int _connectionGeneration = 0;

  String get _root => 'smart-ambulance/v1/gateways/$gatewayId';

  Future<void> _connect() {
    if (_client?.connectionStatus?.state == MqttConnectionState.connected && _connecting == null) return Future.value();
    if (_connecting != null) return _connecting!;
    final generation = ++_connectionGeneration;
    final parentZone = Zone.current;
    // mqtt_client can emit socket-close errors from asynchronous callbacks
    // outside the Future returned by connect/send. Keep that library's socket
    // callbacks in a narrow zone so network failures reach pending sends.
    final connection = Completer<void>();
    runZonedGuarded<void>(
      () {
        _open().then((_) => connection.complete(), onError: (Object error, StackTrace stack) {
          connection.completeError(error, stack);
        });
      },
      (error, stack) {
        if (error is SocketException) {
          if (generation == _connectionGeneration && !_closed) {
            _failPending(error, stack);
            unawaited(_disconnect().catchError((Object _) {}));
          }
        } else {
          parentZone.handleUncaughtError(error, stack);
        }
      },
    );
    return _connecting = connection.future.whenComplete(() => _connecting = null);
  }

  void _failPending(Object error, [StackTrace? stack]) {
    final subscription = _subscribed;
    if (subscription != null && !subscription.isCompleted) subscription.completeError(error, stack);
    for (final pending in _acks.values.toList()) {
      if (!pending.isCompleted) pending.completeError(error, stack);
    }
  }

  Future<void> _open() async {
    if (_client?.connectionStatus?.state == MqttConnectionState.connected) return;
    if (_client != null) await _disconnect();
    if (_closed) throw StateError('MQTT sender is closed.');
    final uri = Uri.tryParse(url);
    if (uri == null || uri.scheme != 'mqtts' || uri.host.isEmpty || uri.userInfo.isNotEmpty || uri.path.isNotEmpty || uri.hasQuery || uri.hasFragment || username.isEmpty || password.isEmpty || !RegExp(r'^[A-Za-z0-9_-]{1,64}$').hasMatch(gatewayId)) {
      throw StateError('Configure a secure MQTT URL, credentials and valid gateway ID.');
    }
    final random = Random.secure();
    final clientId = 'sa_${List.generate(12, (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0')).join()}';
    final client = _clientFactory(uri.host, clientId, uri.hasPort ? uri.port : 8883);
    _client = client;
    _clientZone = Zone.current;
    client.secure = true;
    client.keepAlivePeriod = 30;
    client.connectTimeoutPeriod = 10000;
    client.setProtocolV311();
    client.connectionMessage = MqttConnectMessage().withClientIdentifier(clientId).startClean();
    client.onDisconnected = () {
      _failPending(StateError('MQTT disconnected before acknowledgement.'));
    };
    client.onSubscribed = (topic) {
      if (topic == '$_root/acknowledgements' && _subscribed != null && !_subscribed!.isCompleted) _subscribed!.complete();
    };
    client.onSubscribeFail = (topic) {
      if (topic == '$_root/acknowledgements' && _subscribed != null && !_subscribed!.isCompleted) _subscribed!.completeError(StateError('MQTT acknowledgement subscription rejected.'));
    };
    try {
      await client.connect(username, password).timeout(const Duration(seconds: 15));
      if (_closed || client.connectionStatus?.state != MqttConnectionState.connected) throw StateError('MQTT connection failed.');
      _updates = client.updates!.listen(_onMessages, onError: (Object error, StackTrace stack) {
        _failPending(error, stack);
        unawaited(_disconnect().catchError((Object _) {}));
      });
      _subscribed = Completer<void>();
      _subscribed!.future.ignore();
      final subscription = client.subscribe('$_root/acknowledgements', MqttQos.atLeastOnce);
      if (subscription == null) throw StateError('Could not subscribe to MQTT acknowledgements.');
      await _subscribed!.future.timeout(const Duration(seconds: 10));
      _subscribed = null;
    } catch (_) {
      _subscribed = null;
      await _disconnect();
      rethrow;
    }
  }

  void _onMessages(List<MqttReceivedMessage<MqttMessage>> messages) {
    for (final message in messages) {
      if (message.topic != '$_root/acknowledgements' || message.payload is! MqttPublishMessage) continue;
      try {
        final publish = message.payload as MqttPublishMessage;
        if (publish.header?.retain == true) continue;
        final decoded = jsonDecode(utf8.decode(publish.payload.message));
        if (decoded is Map<String, dynamic>) {
          final pending = _acks[decoded['readingId']];
          if (pending != null && !pending.isCompleted) pending.complete(decoded);
        }
      } catch (_) {
        // Ignore malformed acknowledgements; the queued reading will be retried.
      }
    }
  }

  @override
  Future<void> send(Map<String, Object?> observation) async {
    if (_closed) throw StateError('MQTT sender is closed.');
    await _connect();
    final id = observation['readingId'];
    if (id is! String || id.isEmpty) throw const FormatException('Missing reading ID.');
    if (_acks.containsKey(id)) throw StateError('Reading is already awaiting acknowledgement.');
    final ack = Completer<Map<String, dynamic>>();
    ack.future.ignore();
    _acks[id] = ack;
    try {
      final payload = MqttClientPayloadBuilder()..addUTF8String(jsonEncode(observation));
      _client!.publishMessage('$_root/observations', MqttQos.atLeastOnce, payload.payload!);
      final response = await ack.future.timeout(const Duration(seconds: 15));
      if (response['status'] == 'rejected') throw TelemetryRejectedException(response['error'] is String ? response['error'] as String : 'Cloud rejected the reading.');
      if (response['status'] != 'accepted' || response['durable'] != true || response['readingId'] != id) throw StateError('Cloud did not confirm durable storage.');
    } on TelemetryRejectedException {
      rethrow;
    } catch (_) {
      await _disconnect();
      rethrow;
    } finally {
      _acks.remove(id);
    }
  }

  Future<void> _disconnect() async {
    final updates = _updates;
    _updates = null;
    final client = _client;
    _client = null;
    final clientZone = _clientZone;
    _clientZone = null;
    client?.onDisconnected = null;
    await updates?.cancel();
    if (client != null) {
      if (clientZone != null) { clientZone.runGuarded(client.disconnect); }
      else { client.disconnect(); }
    }
  }

  @override
  void close() { _closed = true; unawaited(_disconnect()); }
}
