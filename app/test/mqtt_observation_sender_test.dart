import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:mqtt_client/mqtt_client.dart';
import 'package:mqtt_client/mqtt_server_client.dart';
import 'package:smart_ambulance_app/telemetry/mqtt_observation_sender.dart';
import 'package:smart_ambulance_app/telemetry/telemetry_queue.dart';

class FakeMqttClient extends MqttServerClient {
  FakeMqttClient() : super.withPort('example.com', 'test', 8883);
  final status = MqttClientConnectionStatus();
  final messages = StreamController<List<MqttReceivedMessage<MqttMessage>>>.broadcast(sync: true);
  String? publishedTopic;
  Map<String, dynamic>? publishedBody;
  Zone? connectionZone;
  bool socketErrorOnDisconnect = false;
  @override
  MqttClientConnectionStatus? get connectionStatus => status;
  @override
  Stream<List<MqttReceivedMessage<MqttMessage>>>? get updates => messages.stream;
  @override
  Future<MqttClientConnectionStatus?> connect([String? username, String? password]) async {
    connectionZone = Zone.current;
    status.state = MqttConnectionState.connected;
    return status;
  }
  @override
  Subscription? subscribe(String topic, MqttQos qosLevel) {
    scheduleMicrotask(() => onSubscribed?.call(topic));
    return Subscription();
  }
  @override
  int publishMessage(String topic, MqttQos qualityOfService, dynamic data, {bool retain = false}) {
    expect(qualityOfService, MqttQos.atLeastOnce);
    expect(retain, isFalse);
    publishedTopic = topic;
    publishedBody = jsonDecode(utf8.decode(List<int>.from(data))) as Map<String, dynamic>;
    return 1;
  }
  void ack(Map<String, Object?> payload, {String topic = 'smart-ambulance/v1/gateways/phone-1/acknowledgements', bool retained = false}) {
    final buffer = MqttClientPayloadBuilder()..addUTF8String(jsonEncode(payload));
    final message = MqttPublishMessage()..publishData(buffer.payload!);
    message.header!.retain = retained;
    messages.add([MqttReceivedMessage<MqttMessage>(topic, message)]);
  }
  @override
  void disconnect() {
    status.state = MqttConnectionState.disconnected;
    if (socketErrorOnDisconnect) {
      scheduleMicrotask(() => throw const SocketException('connection aborted while closing'));
    }
  }
}

class FailedConnectionClient extends FakeMqttClient {
  @override
  Future<MqttClientConnectionStatus?> connect([String? username, String? password]) async {
    throw const SocketException('broker unavailable');
  }
}

void main() {
  test('connection errors cross the MQTT zone and reach the caller', () async {
    final client = FailedConnectionClient();
    final sender = MqttObservationSender(url: 'mqtts://example.com', username: 'user', password: 'secret', gatewayId: 'phone-1', clientFactory: (_, _, _) => client);
    await expectLater(sender.send({'readingId': 'connect-test'}).timeout(const Duration(seconds: 2)), throwsA(isA<SocketException>()));
    sender.close();
    await client.messages.close();
  });
  test('socket errors emitted while closing do not escape', () async {
    final client = FakeMqttClient()..socketErrorOnDisconnect = true;
    final sender = MqttObservationSender(url: 'mqtts://example.com', username: 'user', password: 'secret', gatewayId: 'phone-1', clientFactory: (_, _, _) => client);
    final pending = sender.send({'readingId': 'close-test'});
    await Future<void>.delayed(Duration.zero);
    client.ack({'readingId': 'close-test', 'status': 'accepted', 'durable': true});
    await pending;
    sender.close();
    await Future<void>.delayed(const Duration(milliseconds: 20));
    await client.messages.close();
  });
  test('asynchronous socket errors fail pending sends without escaping the MQTT zone', () async {
    final client = FakeMqttClient();
    final sender = MqttObservationSender(url: 'mqtts://example.com', username: 'user', password: 'secret', gatewayId: 'phone-1', clientFactory: (_, _, _) => client);
    final pending = sender.send({'readingId': 'r-socket'});
    final failure = expectLater(pending, throwsA(isA<SocketException>()));
    final second = sender.send({'readingId': 'r-socket-2'});
    final secondFailure = expectLater(second, throwsA(isA<SocketException>()));
    await Future<void>.delayed(Duration.zero);
    client.connectionZone!.runGuarded(() => throw const SocketException('connection aborted'));
    await failure;
    await secondFailure;
    sender.close();
    await client.messages.close();
  });

  test('MQTT update stream errors fail pending sends', () async {
    final client = FakeMqttClient();
    final sender = MqttObservationSender(url: 'mqtts://example.com', username: 'user', password: 'secret', gatewayId: 'phone-1', clientFactory: (_, _, _) => client);
    final pending = sender.send({'readingId': 'r-stream'});
    final failure = expectLater(pending, throwsA(isA<SocketException>()));
    await Future<void>.delayed(Duration.zero);
    client.messages.addError(const SocketException('connection aborted'), StackTrace.current);
    await failure;
    sender.close();
    await client.messages.close();
  });
  test('requires matching non-retained durable cloud acknowledgement', () async {
    final client = FakeMqttClient();
    final sender = MqttObservationSender(url: 'mqtts://example.com:8883', username: 'user', password: 'secret', gatewayId: 'phone-1', clientFactory: (_, _, _) => client);
    var completed = false;
    final send = sender.send({'readingId': 'r1', 'deviceId': 'टेस्ट'}).then((_) => completed = true);
    await Future<void>.delayed(Duration.zero);
    expect(client.secure, isTrue);
    expect(client.publishedTopic, 'smart-ambulance/v1/gateways/phone-1/observations');
    expect(client.publishedBody?['deviceId'], 'टेस्ट');
    client.ack({'readingId': 'other', 'status': 'accepted', 'durable': true});
    client.ack({'readingId': 'r1', 'status': 'accepted', 'durable': true}, retained: true);
    expect(completed, isFalse);
    client.ack({'readingId': 'r1', 'status': 'accepted', 'durable': true});
    await send;
    expect(completed, isTrue);
    sender.close();
    await client.messages.close();
  });

  test('rejected and insecure MQTT requests never count as uploaded', () async {
    final client = FakeMqttClient();
    final sender = MqttObservationSender(url: 'mqtts://example.com', username: 'user', password: 'secret', gatewayId: 'phone-1', clientFactory: (_, _, _) => client);
    final send = sender.send({'readingId': 'r2'});
    final expectation = expectLater(send, throwsA(isA<TelemetryRejectedException>()));
    await Future<void>.delayed(Duration.zero);
    client.ack({'readingId': 'r2', 'status': 'rejected', 'durable': false});
    await expectation;
    sender.close();
    await client.messages.close();
    final insecure = MqttObservationSender(url: 'mqtt://example.com', username: 'user', password: 'secret', gatewayId: 'phone-1');
    await expectLater(insecure.send({'readingId': 'r3'}), throwsStateError);
    insecure.close();
  });

  test('disconnect before cloud acknowledgement permits retry with the same reading ID', () async {
    final first = FakeMqttClient();
    final second = FakeMqttClient();
    var connection = 0;
    final sender = MqttObservationSender(url: 'mqtts://example.com', username: 'user', password: 'secret', gatewayId: 'phone-1', clientFactory: (_, _, _) => connection++ == 0 ? first : second);
    final reading = <String, Object?>{'readingId': 'retry-1'};
    final pending = sender.send(reading);
    final failure = expectLater(pending, throwsStateError);
    await Future<void>.delayed(Duration.zero);
    first.status.state = MqttConnectionState.disconnected;
    first.onDisconnected?.call();
    await failure;
    final retry = sender.send(reading);
    await Future<void>.delayed(Duration.zero);
    expect(second.publishedBody?['readingId'], 'retry-1');
    second.ack({'readingId': 'retry-1', 'status': 'accepted', 'durable': true, 'duplicate': true});
    await retry;
    sender.close();
    await first.messages.close();
    await second.messages.close();
  });

  test('matches out-of-order acknowledgements for concurrent observations', () async {
    final client = FakeMqttClient();
    var connections = 0;
    final sender = MqttObservationSender(url: 'mqtts://example.com', username: 'user', password: 'secret', gatewayId: 'phone-1', clientFactory: (_, _, _) { connections++; return client; });
    var firstDone = false;
    var secondDone = false;
    final first = sender.send({'readingId': 'first'}).then((_) => firstDone = true);
    final second = sender.send({'readingId': 'second'}).then((_) => secondDone = true);
    await Future<void>.delayed(Duration.zero);
    expect(connections, 1);
    client.ack({'readingId': 'second', 'status': 'accepted', 'durable': true});
    await second;
    expect(secondDone, isTrue);
    expect(firstDone, isFalse);
    client.ack({'readingId': 'first', 'status': 'accepted', 'durable': true});
    await first;
    sender.close();
    await client.messages.close();
  });
}
