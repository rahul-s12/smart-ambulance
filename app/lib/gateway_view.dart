import 'package:flutter/material.dart';

import 'app_theme.dart';
import 'location/location_tracker.dart';
import 'location/location_upload.dart';
import 'trip/trip_controller.dart';
import 'trip/trip_panel.dart';

ThemeData get gatewayTheme => ambulanceTheme(Brightness.dark);

/// Presentation-only device data. The callback retains the real BLE operation.
class GatewayDevice {
  const GatewayDevice({
    required this.name,
    required this.id,
    required this.rssi,
    required this.onConnect,
  });
  final String name, id;
  final int rssi;
  final VoidCallback onConnect;
}

/// Driver screens derived from connection and trip state; owns no BLE timers.
class GatewayView extends StatelessWidget {
  const GatewayView({
    super.key,
    required this.status,
    required this.connected,
    required this.scanning,
    required this.connecting,
    required this.disconnecting,
    required this.scanCompleted,
    required this.devices,
    required this.onScan,
    required this.onDisconnect,
    required this.activeTrip,
    required this.tripStatus,
    required this.onStartTrip,
    required this.onEndTrip,
    this.selectedId,
    this.location,
    required this.locationStatus,
    required this.locationTracking,
    required this.locationUploadStatus,
    this.routeEstimate,
    this.themeMode = ThemeMode.system,
    this.onThemeChanged,
    this.tripBusy = false,
    this.onRetryLocation,
    this.telemetryReceiving = false,
    this.telemetryUploadStatus = 'Telemetry upload unavailable.',
    this.onDemoPress,
    this.onDemoRelease,
    this.onDemoCancel,
    this.demoActive = false,
    this.sensorSourceWarning,
  });
  final ThemeMode themeMode;
  final ValueChanged<ThemeMode>? onThemeChanged;
  final bool tripBusy, telemetryReceiving;
  final bool demoActive;
  final String? sensorSourceWarning;
  final VoidCallback? onDemoPress, onDemoRelease, onDemoCancel;
  final VoidCallback? onRetryLocation;
  final String status;
  final bool connected, scanning, connecting, disconnecting, scanCompleted;
  final String? selectedId;
  final AmbulanceLocation? location;
  final String locationStatus;
  final bool locationTracking;
  final String locationUploadStatus;
  final RouteEstimate? routeEstimate;
  final String telemetryUploadStatus;
  final List<GatewayDevice> devices;
  final VoidCallback onScan, onDisconnect;
  final ActiveTrip? activeTrip;
  final String tripStatus;
  final Future<void> Function(TripConfiguration) onStartTrip;
  final Future<void> Function() onEndTrip;

  bool get busy => scanning || connecting || disconnecting;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text(
        'Smart Ambulance',
        style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
      ),
      actions: [
        PopupMenuButton<ThemeMode>(
          tooltip: 'Appearance',
          initialValue: themeMode,
          icon: const Icon(Icons.brightness_6_outlined),
          onSelected: onThemeChanged,
          itemBuilder: (_) => [
            for (final mode in ThemeMode.values)
              CheckedPopupMenuItem(
                value: mode,
                checked: themeMode == mode,
                child: Text(switch (mode) {
                  ThemeMode.light => 'Light',
                  ThemeMode.dark => 'Dark',
                  ThemeMode.system => 'System',
                }),
              ),
          ],
        ),
        if (connected)
          IconButton(
            tooltip: 'Disconnect',
            onPressed: connecting || disconnecting ? null : onDisconnect,
            icon: const Icon(Icons.link_off_rounded),
          ),
      ],
    ),
    bottomNavigationBar: activeTrip == null
        ? null
        : SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(24, 12, 24, 16),
              child: Center(
                heightFactor: 1,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 512),
                  child: SizedBox(
                    width: double.infinity,
                    child: OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(
                        backgroundColor: Theme.of(context)
                            .colorScheme
                            .surfaceContainerLow,
                        foregroundColor: Theme.of(context).colorScheme.error,
                        side: BorderSide(
                          color: Theme.of(context).colorScheme.error
                              .withValues(alpha: 0.4),
                        ),
                      ),
                      onPressed: tripBusy ? null : () => onEndTrip(),
                      icon: const Icon(Icons.stop_rounded),
                      label: Text(tripBusy ? 'Please wait…' : 'End trip'),
                    ),
                  ),
                ),
              ),
            ),
          ),
    body: SafeArea(
      child: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560),
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(24, 24, 24, 32),
            child: activeTrip != null
                ? _journey(context)
                : connected && !connecting
                ? _setup(context)
                : _connection(context),
          ),
        ),
      ),
    ),
  );

  Widget _heading(BuildContext context, String title, String subtitle) =>
      Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: Theme.of(context).textTheme.headlineMedium?.copyWith(
              fontWeight: FontWeight.w600,
              color: Theme.of(context).colorScheme.primary,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            subtitle,
            style: TextStyle(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 28),
        ],
      );

  Widget _connection(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      const SizedBox(height: 24),
      Center(child: _deviceArtwork(context)),
      const SizedBox(height: 28),
      _heading(
        context,
        activeTrip == null ? 'Connect your device' : 'Reconnect your device',
        'Keep the ambulance sensor powered on and nearby.',
      ),
      Text(status),
      const SizedBox(height: 24),
      FilledButton.icon(
        onPressed: busy ? null : onScan,
        icon: const Icon(Icons.bluetooth_searching),
        label: Text(
          scanning
              ? 'Scanning…'
              : connecting
              ? 'Connecting…'
              : activeTrip == null
              ? 'Find device'
              : 'Reconnect',
        ),
      ),
      if (scanCompleted && devices.isEmpty && !scanning)
        const Padding(
          padding: EdgeInsets.only(top: 16),
          child: Text('No matching devices found'),
        ),
      for (final device in devices)
        Padding(
          padding: const EdgeInsets.only(top: 12),
          child: Card.outlined(
            child: ListTile(
              contentPadding: const EdgeInsets.all(16),
              leading: const Icon(Icons.bluetooth),
              title: Text(
                device.name.isEmpty ? 'Ambulance sensor' : device.name,
              ),
              subtitle: Text(
                connecting && selectedId == device.id
                    ? 'Connecting…'
                    : 'Tap to connect',
              ),
              onTap: connecting || disconnecting ? null : device.onConnect,
            ),
          ),
        ),
    ],
  );

  Widget _setup(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      _heading(
        context,
        'Where are you heading?',
        'Device connected. Select your assigned hospital to begin.',
      ),
      if (status.contains('failed') || status.startsWith('Could not')) ...[
        Text(status),
        const SizedBox(height: 12),
      ],
      Container(
        padding: const EdgeInsets.all(20),
        decoration: _panelDecoration(context),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: Theme.of(context).colorScheme.secondaryContainer,
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Icon(
                    Icons.local_hospital_outlined,
                    color: Theme.of(context).colorScheme.secondary,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    'Your destination',
                    style: Theme.of(context).textTheme.titleMedium
                        ?.copyWith(fontWeight: FontWeight.w600),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 24),
            TripPanel(
              activeTrip: null,
              status: tripStatus,
              onStart: onStartTrip,
              onEnd: onEndTrip,
              busy: tripBusy,
            ),
          ],
        ),
      ),
      const SizedBox(height: 16),
      Text(locationUploadStatus, style: Theme.of(context).textTheme.bodySmall),
    ],
  );

  Widget _journey(BuildContext context) {
    final fix = location;
    final route = routeEstimate;
    final colors = Theme.of(context).colorScheme;
    final statusColor = telemetryReceiving
        ? colors.onSecondaryContainer
        : colors.onTertiaryContainer;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _destinationCard(context),
        const SizedBox(height: 20),
        if (sensorSourceWarning != null) ...[
          Text(sensorSourceWarning!, style: TextStyle(color: colors.error)),
          const SizedBox(height: 12),
        ],
        if (status.contains('failed') || status.startsWith('Could not')) ...[
          Text(status),
          const SizedBox(height: 12),
        ],
        Card.filled(
          color: telemetryReceiving
              ? colors.secondaryContainer
              : colors.tertiaryContainer,
          margin: EdgeInsets.zero,
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      telemetryReceiving
                          ? Icons.sensors_rounded
                          : Icons.hourglass_top_rounded,
                      color: statusColor,
                      size: 20,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        telemetryReceiving
                            ? 'Telemetry receiving'
                            : "Telemetry hasn’t started yet",
                        style: TextStyle(
                          fontWeight: FontWeight.w600,
                          color: statusColor,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  connected
                      ? (telemetryReceiving
                            ? telemetryUploadStatus
                            : 'Waiting for sensor readings. Retrying automatically…')
                      : 'Device disconnected. Trip and GPS remain active.',
                  style: TextStyle(color: statusColor, height: 1.4),
                ),
              ],
            ),
          ),
        ),
        if (onDemoPress != null) ...[
          const SizedBox(height: 16),
          Listener(
            onPointerDown: (_) => onDemoPress?.call(),
            onPointerUp: (_) => onDemoRelease?.call(),
            onPointerCancel: (_) => onDemoCancel?.call(),
            child: OutlinedButton.icon(
              onPressed: () {},
              icon: const Icon(Icons.science_outlined),
              label: Text(demoActive ? 'Demo readings active' : 'Tap or hold for abnormal demo'),
            ),
          ),
          Text(
            demoActive
                ? 'Demo active: sensor uploads are paused until the demo ends.'
                : 'Simulated demo readings temporarily pause sensor uploads.',
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ],
        if (!connected || connecting) ...[
          const SizedBox(height: 16),
          _connection(context),
        ],
        const SizedBox(height: 28),
        Row(
          children: [
            Icon(Icons.near_me_outlined, color: colors.primary, size: 22),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                'Ambulance location',
                style: Theme.of(context).textTheme.titleLarge
                    ?.copyWith(color: colors.primary),
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        Text(locationStatus, style: Theme.of(context).textTheme.bodySmall),
        if (!locationTracking)
          TextButton(
            onPressed: onRetryLocation,
            child: const Text('Retry GPS'),
          ),
        const SizedBox(height: 8),
        Text(
          locationUploadStatus,
          style: Theme.of(context).textTheme.bodySmall,
        ),
        const SizedBox(height: 20),
        _value(
          context,
          'Speed',
          fix?.speedMetersPerSecond == null
              ? '—'
              : '${(fix!.speedMetersPerSecond! * 3.6).toStringAsFixed(1)} km/h',
          prominent: true,
        ),
        const SizedBox(height: 14),
        LayoutBuilder(
          builder: (context, constraints) {
            final columns =
                constraints.maxWidth >= 320 &&
                    MediaQuery.textScalerOf(context).scale(14) <= 19
                ? 3
                : 1;
            final width = (constraints.maxWidth - (columns - 1) * 10) / columns;
            return Wrap(
              spacing: 10,
              runSpacing: 10,
              children: [
                _routeTile(
                  context,
                  width,
                  Icons.route_rounded,
                  'Route distance',
                  route == null
                      ? '—'
                      : '${(route.distanceMeters / 1000).toStringAsFixed(1)} km',
                ),
                _routeTile(
                  context,
                  width,
                  Icons.schedule_rounded,
                  'ETA',
                  route == null
                      ? '—'
                      : '${(route.durationSeconds / 60).ceil()} min',
                ),
                _routeTile(
                  context,
                  width,
                  Icons.flag_outlined,
                  'Arrival',
                  route == null
                      ? '—'
                      : TimeOfDay.fromDateTime(route.eta.toLocal())
                            .format(context),
                ),
              ],
            );
          },
        ),
        const SizedBox(height: 20),
        Container(
          padding: const EdgeInsets.all(18),
          decoration: _panelDecoration(context),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Icon(
                    Icons.gps_fixed_rounded,
                    size: 18,
                    color: colors.primary,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'GPS details',
                      style: Theme.of(context).textTheme.titleSmall,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              _value(
                context,
                'Latitude',
                fix?.latitude.toStringAsFixed(6) ?? '—',
              ),
              _value(
                context,
                'Longitude',
                fix?.longitude.toStringAsFixed(6) ?? '—',
              ),
              const Divider(height: 20),
              _value(
                context,
                'Accuracy',
                fix == null
                    ? '—'
                    : '±${fix.accuracyMeters.toStringAsFixed(0)} m',
              ),
            ],
          ),
        ),
      ],
    );
  }

  BoxDecoration _panelDecoration(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return BoxDecoration(
      color: colors.surfaceContainerLow,
      borderRadius: BorderRadius.circular(22),
      border: Border.all(color: colors.outlineVariant.withValues(alpha: 0.7)),
      boxShadow: [
        BoxShadow(
          color: Colors.black.withValues(
            alpha: Theme.of(context).brightness == Brightness.dark
                ? 0.12
                : 0.035,
          ),
          blurRadius: 18,
          offset: const Offset(0, 6),
        ),
      ],
    );
  }

  Widget _deviceArtwork(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return SizedBox(
      width: 200,
      height: 180,
      child: Stack(
        alignment: Alignment.center,
        children: [
          Container(
            width: 176,
            height: 176,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              border: Border.all(color: colors.primary.withValues(alpha: 0.12)),
            ),
          ),
          Container(
            width: 142,
            height: 142,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: colors.primaryContainer.withValues(alpha: 0.45),
            ),
          ),
          Transform.rotate(
            angle: -0.08,
            child: Container(
              width: 100,
              height: 112,
              decoration: BoxDecoration(
                gradient: const LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [Color(0xff315d91), Color(0xff163958)],
                ),
                borderRadius: BorderRadius.circular(28),
                boxShadow: [
                  BoxShadow(
                    color: colors.primary.withValues(alpha: 0.2),
                    blurRadius: 24,
                    offset: const Offset(0, 10),
                  ),
                ],
              ),
              child: const Icon(
                Icons.bluetooth_rounded,
                size: 54,
                color: Colors.white,
              ),
            ),
          ),
          Positioned(
            right: 24,
            bottom: 20,
            child: Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: colors.secondaryContainer,
                shape: BoxShape.circle,
                border: Border.all(color: colors.surface, width: 4),
              ),
              child: Icon(
                Icons.sensors_rounded,
                color: colors.secondary,
                size: 22,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _destinationCard(BuildContext context) => Container(
    clipBehavior: Clip.antiAlias,
    decoration: BoxDecoration(
      borderRadius: BorderRadius.circular(26),
      gradient: const LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [Color(0xff244d7c), Color(0xff133449)],
      ),
      boxShadow: [
        BoxShadow(
          color: const Color(0xff173b63).withValues(alpha: 0.18),
          blurRadius: 20,
          offset: const Offset(0, 8),
        ),
      ],
    ),
    child: Stack(
      children: [
        Positioned(
          right: -35,
          top: -45,
          child: ExcludeSemantics(
            child: Icon(
              Icons.explore_outlined,
              size: 190,
              color: Colors.white.withValues(alpha: 0.07),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Icon(
                    Icons.navigation_rounded,
                    color: Color(0xff9fe7d6),
                    size: 18,
                  ),
                  const SizedBox(width: 8),
                  const Expanded(
                    child: Text(
                      'TRIP IN PROGRESS',
                      style: TextStyle(
                        color: Color(0xffb9d3ef),
                        fontSize: 11,
                        letterSpacing: 1.4,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              const Text(
                'On the way',
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 30,
                  fontWeight: FontWeight.w700,
                  letterSpacing: -0.5,
                ),
              ),
              const SizedBox(height: 22),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.09),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Icon(
                      Icons.local_hospital_outlined,
                      color: Color(0xff9fe7d6),
                      size: 22,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        activeTrip!.configuration.hospitalName,
                        style: const TextStyle(
                          color: Colors.white,
                          height: 1.4,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ],
    ),
  );

  Widget _routeTile(
    BuildContext context,
    double width,
    IconData icon,
    String label,
    String value,
  ) {
    final colors = Theme.of(context).colorScheme;
    return Container(
      width: width,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 18),
      decoration: _panelDecoration(context),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 22, color: colors.secondary),
          const SizedBox(height: 14),
          ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 34),
            child: Text(
              label,
              style: TextStyle(color: colors.onSurfaceVariant, fontSize: 12),
            ),
          ),
          const SizedBox(height: 6),
          Text(
            value,
            style: TextStyle(
              color: colors.onSurface,
              fontSize: 18,
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
      ),
    );
  }

  Widget _value(
    BuildContext context,
    String label,
    String value, {
    bool prominent = false,
  }) => Container(
    padding: prominent
        ? const EdgeInsets.all(20)
        : const EdgeInsets.symmetric(vertical: 8),
    decoration: prominent
        ? BoxDecoration(
            gradient: LinearGradient(
              colors: [
                Theme.of(context).colorScheme.primaryContainer,
                Theme.of(context).colorScheme.surfaceContainerLow,
              ],
            ),
            border: Border.all(
              color: Theme.of(context).colorScheme.outlineVariant,
            ),
            borderRadius: BorderRadius.circular(22),
          )
        : null,
    child: Wrap(
      alignment: WrapAlignment.spaceBetween,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 20,
      runSpacing: 6,
      children: [
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (prominent) ...[
              Icon(
                Icons.speed_rounded,
                color: Theme.of(context).colorScheme.primary,
                size: 22,
              ),
              const SizedBox(width: 10),
            ],
            Text(
              label,
              style: TextStyle(
                color: prominent
                    ? Theme.of(context).colorScheme.onPrimaryContainer
                    : Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
        Text(
          value,
          style: prominent
              ? Theme.of(context).textTheme.headlineMedium?.copyWith(
                  color: Theme.of(context).colorScheme.onPrimaryContainer,
                  fontWeight: FontWeight.w600,
                )
              : Theme.of(context).textTheme.titleMedium?.copyWith(
                  color: label == 'ETA' || label == 'Arrival'
                      ? Theme.of(context).colorScheme.secondary
                      : null,
                  fontWeight: FontWeight.w600,
                ),
        ),
      ],
    ),
  );
}
