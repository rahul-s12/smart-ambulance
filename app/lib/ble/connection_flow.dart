import 'dart:async';

import 'package:flutter_blue_plus/flutter_blue_plus.dart';

/// Retries transient Android GATT failures during connection or service setup.
Future<void> connectWithTransientRetry({
  required Future<void> Function() connect,
  required Future<void> Function() disconnect,
  required bool Function() canRetry,
  void Function()? onRetry,
}) async {
  try {
    await connect();
  } on FlutterBluePlusException catch (error) {
    if (error.platform != ErrorPlatform.android ||
        !{
          'connect',
          'discoverServices',
          'setNotifyValue',
        }.contains(error.function) ||
        !{8, 62, 133}.contains(error.code) ||
        !canRetry()) {
      rethrow;
    }
    onRetry?.call();
    // Release the failed GATT handle before making one new direct connection.
    await disconnect();
    if (!canRetry()) rethrow;
    await Future<void>.delayed(const Duration(milliseconds: 500));
    if (!canRetry()) rethrow;
    await connect();
  }
}

/// Reuse an Android bond, or wait for an existing pairing operation to finish.
Future<void> ensureAndroidBond({
  required Future<BluetoothBondState> Function() currentState,
  required Future<BluetoothBondState> Function() waitForBonding,
  required Future<void> Function() createBond,
  void Function()? onPairing,
}) async {
  var state = await currentState();
  if (state == BluetoothBondState.bonding) {
    state = await waitForBonding();
    if (state != BluetoothBondState.bonded) {
      throw StateError('Bluetooth pairing was not completed.');
    }
  }
  if (state == BluetoothBondState.bonded) return;
  onPairing?.call();
  await createBond();
}
