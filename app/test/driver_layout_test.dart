import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_ambulance_app/app_theme.dart';
import 'package:smart_ambulance_app/gateway_view.dart';
import 'package:smart_ambulance_app/location/location_tracker.dart';
import 'package:smart_ambulance_app/location/location_upload.dart';
import 'package:smart_ambulance_app/trip/trip_controller.dart';

void main() {
  setUpAll(() async {
    const fontPath = String.fromEnvironment('UI_PREVIEW_FONT');
    if (fontPath.isNotEmpty) {
      final font = FontLoader('Roboto')
        ..addFont(
          File(fontPath)
              .readAsBytes()
              .then((bytes) => ByteData.sublistView(bytes)),
        );
      await font.load();
      final icons = FontLoader('MaterialIcons')
        ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'));
      await icons.load();
    }
  });
  for (final brightness in Brightness.values) {
    for (final scale in [1.0, 2.0]) {
      testWidgets('active trip layout in $brightness at $scale', (
        tester,
      ) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final boundary = GlobalKey();
        await tester.pumpWidget(
          RepaintBoundary(
            key: boundary,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: ambulanceTheme(brightness),
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context)
                    .copyWith(textScaler: TextScaler.linear(scale)),
                child: child!,
              ),
              home: GatewayView(
                status: 'Connected',
                connected: true,
                scanning: false,
                connecting: false,
                disconnecting: false,
                scanCompleted: false,
                devices: const [],
                onScan: () {},
                onDisconnect: () {},
                activeTrip: ActiveTrip(
                  configuration: TripConfiguration(
                    ambulanceId: 'SIM-AMB-001',
                    destination: demoHospitalDestinations.first,
                  ),
                  startedAt: DateTime(2026),
                ),
                tripStatus: '',
                onStartTrip: (_) async {},
                onEndTrip: () async {},
                location: AmbulanceLocation(
                  latitude: 13.1021,
                  longitude: 77.5985,
                  accuracyMeters: 8,
                  speedMetersPerSecond: 8,
                  capturedAt: DateTime(2026),
                ),
                locationStatus: 'Location tracking active.',
                locationTracking: true,
                locationUploadStatus: 'Location uploaded.',
                telemetryReceiving: true,
                telemetryUploadStatus: 'All readings uploaded.',
                routeEstimate: RouteEstimate(
                  distanceMeters: 2400,
                  durationSeconds: 360,
                  eta: DateTime(2026, 11, 13, 14, 36),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('28.8 km/h'), findsOneWidget);
        expect(find.text('6 min'), findsOneWidget);
        expect(tester.takeException(), isNull);
        if (const bool.fromEnvironment('WRITE_UI_PREVIEWS') && scale == 1) {
          final render =
              boundary.currentContext!.findRenderObject()!
                  as RenderRepaintBoundary;
          await tester.runAsync(() async {
            final image = await render.toImage();
            final bytes = await image.toByteData(
              format: ui.ImageByteFormat.png,
            );
            final file = File('build/driver-${brightness.name}.png');
            await file.parent.create(recursive: true);
            await file.writeAsBytes(bytes!.buffer.asUint8List());
            image.dispose();
          });
        }
        await tester.ensureVisible(find.text('End trip'));
        expect(tester.takeException(), isNull);
      });
    }
  }
}
