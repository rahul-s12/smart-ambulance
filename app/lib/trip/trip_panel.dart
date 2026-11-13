import 'package:flutter/material.dart';

import 'trip_controller.dart';

class TripPanel extends StatefulWidget {
  const TripPanel({
    super.key,
    required this.activeTrip,
    required this.status,
    required this.onStart,
    required this.onEnd,
    this.busy = false,
  });
  final ActiveTrip? activeTrip;
  final String status;
  final bool busy;
  final Future<void> Function(TripConfiguration) onStart;
  final Future<void> Function() onEnd;
  @override
  State<TripPanel> createState() => _TripPanelState();
}

class _TripPanelState extends State<TripPanel> {
  HospitalDestination? _destination;
  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      DropdownButtonFormField<HospitalDestination>(
        initialValue: _destination,
        isExpanded: true,
        decoration: const InputDecoration(labelText: 'Assigned hospital'),
        items: [
          for (final destination in demoHospitalDestinations)
            DropdownMenuItem(
              value: destination,
              child: Text(destination.name, overflow: TextOverflow.ellipsis),
            ),
        ],
        onChanged: widget.busy
            ? null
            : (value) => setState(() => _destination = value),
      ),
      const SizedBox(height: 12),
      Text(
        'Demo hospital location · approximate destination',
        style: Theme.of(context).textTheme.bodySmall,
      ),
      const SizedBox(height: 24),
      FilledButton.icon(
        onPressed: widget.busy || _destination == null
            ? null
            : () => widget.onStart(
                TripConfiguration(
                  ambulanceId: const String.fromEnvironment(
                    'AMBULANCE_ID',
                    defaultValue: 'SIM-AMB-001',
                  ),
                  destination: _destination,
                ),
              ),
        icon: const Icon(Icons.navigation_outlined),
        label: Text(widget.busy ? 'Please wait…' : 'Start trip'),
      ),
    ],
  );
}
