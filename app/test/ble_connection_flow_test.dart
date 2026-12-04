import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_ambulance_app/ble/connection_flow.dart';

void main() {
  test('native disconnect during discovery retries once', () async {
    var attempts = 0;
    var disconnects = 0;
    await connectWithTransientRetry(
      connect: () async {
        if (++attempts == 1) {
          throw PlatformException(code: 'discoverServices', message: 'device is disconnected');
        }
      },
      disconnect: () async => disconnects++,
      canRetry: () => true,
    );
    expect(attempts, 2);
    expect(disconnects, 1);
  });

  test('unrelated native discovery errors are not retried', () async {
    var attempts = 0;
    await expectLater(connectWithTransientRetry(
      connect: () async { attempts++; throw PlatformException(code: 'discoverServices', message: 'permission denied'); },
      disconnect: () async {}, canRetry: () => true,
    ), throwsA(isA<PlatformException>()));
    expect(attempts, 1);
  });
  test('disconnect during service discovery retries connection once', () async {
    var attempts = 0;
    var disconnects = 0;
    await connectWithTransientRetry(
      connect: () async {
        if (++attempts == 1) {
          throw FlutterBluePlusException(ErrorPlatform.fbp, 'discoverServices',
              FbpErrorCode.deviceIsDisconnected.index, 'Device is disconnected');
        }
      },
      disconnect: () async => disconnects++,
      canRetry: () => true,
    );
    expect(attempts, 2);
    expect(disconnects, 1);
  });
  test(
    'transient service setup failure retries the entire connection',
    () async {
      var attempts = 0;
      var disconnects = 0;
      await connectWithTransientRetry(
        connect: () async {
          if (++attempts == 1) {
            throw FlutterBluePlusException(
              ErrorPlatform.android,
              'discoverServices',
              133,
              'GATT error',
            );
          }
        },
        disconnect: () async => disconnects++,
        canRetry: () => true,
      );
      expect(attempts, 2);
      expect(disconnects, 1);
    },
  );
  test('existing bond does not start pairing again', () async {
    var pairCalls = 0;
    await ensureAndroidBond(
      currentState: () async => BluetoothBondState.bonded,
      waitForBonding: () async => BluetoothBondState.bonded,
      createBond: () async => pairCalls++,
    );
    expect(pairCalls, 0);
  });

  test(
    'unbonded device pairs once and in-progress pairing is awaited',
    () async {
      var pairCalls = 0;
      await ensureAndroidBond(
        currentState: () async => BluetoothBondState.none,
        waitForBonding: () async => BluetoothBondState.bonded,
        createBond: () async => pairCalls++,
      );
      await ensureAndroidBond(
        currentState: () async => BluetoothBondState.bonding,
        waitForBonding: () async => BluetoothBondState.bonded,
        createBond: () async => pairCalls++,
      );
      expect(pairCalls, 1);
      await expectLater(
        ensureAndroidBond(
          currentState: () async => BluetoothBondState.bonding,
          waitForBonding: () async => BluetoothBondState.none,
          createBond: () async => pairCalls++,
        ),
        throwsStateError,
      );
      expect(pairCalls, 1);
    },
  );

  test('transient Android GATT failure closes and retries once', () async {
    var attempts = 0;
    var disconnects = 0;
    await connectWithTransientRetry(
      connect: () async {
        if (++attempts == 1) {
          throw FlutterBluePlusException(
            ErrorPlatform.android,
            'connect',
            133,
            'GATT error',
          );
        }
      },
      disconnect: () async => disconnects++,
      canRetry: () => true,
    );
    expect(attempts, 2);
    expect(disconnects, 1);
  });

  test('pairing or non-transient errors are not retried', () async {
    var attempts = 0;
    await expectLater(
      connectWithTransientRetry(
        connect: () async {
          attempts++;
          throw FlutterBluePlusException(
            ErrorPlatform.fbp,
            'createBond',
            FbpErrorCode.createBondFailed.index,
            'pairing failed',
          );
        },
        disconnect: () async {},
        canRetry: () => true,
      ),
      throwsA(isA<FlutterBluePlusException>()),
    );
    expect(attempts, 1);
  });
}
