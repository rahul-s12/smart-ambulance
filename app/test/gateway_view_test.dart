import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_ambulance_app/gateway_view.dart';
import 'package:smart_ambulance_app/app_theme.dart';
import 'package:smart_ambulance_app/trip/trip_panel.dart';
import 'package:smart_ambulance_app/trip/trip_controller.dart';

GatewayView gatewayForTest({bool connected = true}) => GatewayView(
  status: 'Ready to scan for Smart_Ambulance',
  connected: connected,
  scanning: false,
  connecting: false,
  disconnecting: false,
  scanCompleted: false,
  devices: const [],
  onScan: () {},
  onDisconnect: () {},
  locationStatus: '',
  locationTracking: false,
  locationUploadStatus: '',
  activeTrip: null,
  tripStatus: '',
  onStartTrip: (_) async {},
  onEndTrip: () async {},
);

void main() {
  testWidgets('connection screen contains only device setup', (tester) async {
    await tester.pumpWidget(
      MaterialApp(home: gatewayForTest(connected: false)),
    );
    expect(find.text('Connect your device'), findsOneWidget);
    expect(find.text('Start trip'), findsNothing);
    expect(find.text('Ambulance location'), findsNothing);
    expect(find.text('Patient vitals'), findsNothing);
  });

  for (final brightness in Brightness.values) {
    for (final size in [const Size(320, 740), const Size(844, 390)]) {
      for (final scale in [1.0, 2.0]) {
        testWidgets('setup fits $size $scale $brightness', (tester) async {
          tester.view.physicalSize = size;
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);
          await tester.pumpWidget(
            MaterialApp(
              theme: ambulanceTheme(brightness),
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context)
                    .copyWith(textScaler: TextScaler.linear(scale)),
                child: child!,
              ),
              home: gatewayForTest(),
            ),
          );
          await tester.pumpAndSettle();
          expect(find.text('Start trip'), findsOneWidget);
          expect(find.text('Patient vitals'), findsNothing);
          expect(find.text('78'), findsNothing);
          expect(find.byTooltip('Disconnect'), findsOneWidget);
          expect(tester.takeException(), isNull);
        });
      }
    }
  }

  testWidgets('hospital is required and ambulance identity is configured', (
    tester,
  ) async {
    TripConfiguration? started;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: TripPanel(
            activeTrip: null,
            status: '',
            onStart: (configuration) async {
              started = configuration;
            },
            onEnd: () async {},
          ),
        ),
      ),
    );
    expect(
      tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
      isNull,
    );
    await tester.tap(find.byType(DropdownButtonFormField<HospitalDestination>));
    await tester.pumpAndSettle();
    await tester.tap(find.text(demoHospitalDestinations.first.name).last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Start trip'));
    expect(started?.destination, demoHospitalDestinations.first);
    expect(started?.ambulanceId, 'SIM-AMB-001');
  });

  testWidgets(
    'active trip keeps location and end action after sensor disconnect',
    (tester) async {
      var ends = 0;
      final view = GatewayView(
        status: 'Disconnected',
        connected: false,
        scanning: false,
        connecting: false,
        disconnecting: false,
        scanCompleted: false,
        devices: const [],
        onScan: () {},
        onDisconnect: () {},
        activeTrip: ActiveTrip(
          configuration: TripConfiguration(
            ambulanceId: 'AMB-001',
            destination: demoHospitalDestinations.first,
          ),
          startedAt: DateTime.now(),
        ),
        tripStatus: '',
        onStartTrip: (_) async {},
        onEndTrip: () async {
          ends++;
        },
        locationStatus: 'Tracking',
        locationTracking: true,
        locationUploadStatus: 'Location uploaded',
      );
      await tester.pumpWidget(MaterialApp(home: view));
      expect(find.text('On the way'), findsOneWidget);
      expect(find.text('Reconnect'), findsOneWidget);
      expect(find.text('Latitude'), findsOneWidget);
      expect(find.text('ETA'), findsOneWidget);
      await tester.ensureVisible(find.text('End trip'));
      await tester.tap(find.text('End trip'));
      expect(ends, 1);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('appearance menu exposes all three modes', (tester) async {
    await tester.pumpWidget(MaterialApp(home: gatewayForTest()));
    await tester.tap(find.byTooltip('Appearance'));
    await tester.pumpAndSettle();
    for (final label in ['Light', 'Dark', 'System']) {
      expect(find.text(label), findsOneWidget);
    }
  });

  testWidgets('active demo clearly says sensor uploads are paused', (tester) async {
    await tester.pumpWidget(MaterialApp(home: GatewayView(
      status: 'Connected', connected: true, scanning: false, connecting: false,
      disconnecting: false, scanCompleted: false, devices: const [],
      onScan: () {}, onDisconnect: () {},
      activeTrip: ActiveTrip(configuration: TripConfiguration(ambulanceId: 'AMB', destination: demoHospitalDestinations.first), startedAt: DateTime.now()),
      tripStatus: '', onStartTrip: (_) async {}, onEndTrip: () async {},
      locationStatus: '', locationTracking: true, locationUploadStatus: '',
      demoActive: true, onDemoPress: () {}, onDemoRelease: () {},
    )));
    expect(find.text('Demo active: sensor uploads are paused until the demo ends.'), findsOneWidget);
  });
}
