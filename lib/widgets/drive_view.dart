/// Safety-guarded virtual analog joystick for manual TrackMate driving.
///
/// Streams POST /api/drive at 10 Hz while held and immediately sends
/// POST /api/drive/stop on finger release, tab hide, app background/lock,
/// or any network/safety error.
library;

import 'dart:async';
import 'dart:math' as math;

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../api/trackmate_client.dart';
import '../state/status_provider.dart';

enum DriveSpeedMode { slow, normal }

class DriveView extends ConsumerStatefulWidget {
  const DriveView({
    super.key,
    required this.active,
    this.onStop,
    this.onOpenSettings,
  });

  final bool active;
  final VoidCallback? onStop;
  final VoidCallback? onOpenSettings;

  @override
  ConsumerState<DriveView> createState() => _DriveViewState();
}

class _DriveViewState extends ConsumerState<DriveView>
    with WidgetsBindingObserver {
  DriveSpeedMode _speedMode = DriveSpeedMode.slow; // Default Slow (50% caps)
  Offset _knob = Offset.zero; // Normalized [-1, 1] inside unit circle
  DriveVelocity _velocity = DriveVelocity.zero;
  bool _dragging = false;
  bool _sending = false;
  bool _guestOrForbidden = false;
  bool _canConfirmUnplugged = false;
  bool _needsSettings = false;
  String? _bannerMessage;
  Timer? _streamTimer;
  TrackMateClient? _lastClient;

  bool get _canDrive => widget.active && !_guestOrForbidden;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didUpdateWidget(covariant DriveView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.active && !widget.active) {
      _haltDrive(sendStop: true);
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) {
      _haltDrive(sendStop: true);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _streamTimer?.cancel();
    _streamTimer = null;
    if (_dragging) {
      final client = ref.read(clientProvider);
      client?.driveStop().catchError((_) => '');
    }
    super.dispose();
  }

  void _updateKnobFromLocal(Offset localPos, double radius) {
    final center = Offset(radius, radius);
    final delta = localPos - center;
    final dist = delta.distance;
    final clamped =
        dist > radius && dist > 0 ? delta * (radius / dist) : delta;
    final norm = Offset(clamped.dx / radius, clamped.dy / radius);
    final vel = mapJoystickToVelocity(
      norm.dx,
      norm.dy,
      slowMode: _speedMode == DriveSpeedMode.slow,
    );
    setState(() {
      _knob = norm;
      _velocity = vel;
    });
  }

  void _onPanStart(DragStartDetails details, double radius) {
    if (!_canDrive) return;
    setState(() {
      _dragging = true;
      _bannerMessage = null;
      _canConfirmUnplugged = false;
      _needsSettings = false;
    });
    _updateKnobFromLocal(details.localPosition, radius);
    _startStreaming();
  }

  void _onPanUpdate(DragUpdateDetails details, double radius) {
    if (!_dragging || !_canDrive) return;
    _updateKnobFromLocal(details.localPosition, radius);
  }

  void _onPanEndOrCancel() {
    _haltDrive(sendStop: true);
  }

  void _startStreaming() {
    _streamTimer?.cancel();
    _sendTick();
    _streamTimer = Timer.periodic(
      const Duration(milliseconds: 100), // 10 Hz
      (_) => _sendTick(),
    );
  }

  Future<void> _sendTick() async {
    if (!_dragging || !_canDrive || _sending) return;
    final client = ref.read(clientProvider);
    if (client == null) {
      _haltDrive(sendStop: false);
      return;
    }
    _sending = true;
    final vel = _velocity;
    try {
      await client.drive(linear: vel.linear, angular: vel.angular);
    } on TrackMateApiException catch (e) {
      HapticFeedback.heavyImpact();
      _haltDrive(sendStop: false);
      if (!mounted) return;
      setState(() {
        _bannerMessage = e.isForbidden
            ? 'Manual drive requires a master token — guest tokens are lights-only.'
            : e.message;
        _guestOrForbidden = e.isForbidden;
        _canConfirmUnplugged = e.canConfirmUnplugged;
        _needsSettings = e.needsSettings;
      });
    } catch (_) {
      HapticFeedback.heavyImpact();
      _haltDrive(sendStop: true);
      if (!mounted) return;
      setState(() {
        _bannerMessage = 'Network error — drive stopped for safety.';
      });
    } finally {
      _sending = false;
    }
  }

  void _haltDrive({required bool sendStop}) {
    final wasDragging = _dragging;
    _streamTimer?.cancel();
    _streamTimer = null;
    if (mounted) {
      setState(() {
        _dragging = false;
        _knob = Offset.zero;
        _velocity = DriveVelocity.zero;
      });
    } else {
      _dragging = false;
      _knob = Offset.zero;
      _velocity = DriveVelocity.zero;
    }
    if (sendStop && wasDragging) {
      final client = ref.read(clientProvider);
      client?.driveStop().catchError((_) => '');
    }
  }

  Future<void> _confirmUnplugged() async {
    final client = ref.read(clientProvider);
    if (client == null) return;
    try {
      await client.confirmUnplugged();
      ref.read(statusRefreshTickProvider.notifier).state++;
      if (!mounted) return;
      setState(() {
        _canConfirmUnplugged = false;
        _bannerMessage = 'Unplug confirmed — drag joystick to drive.';
      });
    } on TrackMateApiException catch (e) {
      HapticFeedback.heavyImpact();
      if (!mounted) return;
      setState(() {
        _bannerMessage = e.message;
        _needsSettings = e.needsSettings;
        _guestOrForbidden = e.isForbidden;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _bannerMessage = '$e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final status =
        ref.watch(statusProvider).valueOrNull ?? TrackMateStatus.offline;
    final client = ref.watch(clientProvider);
    if (client != _lastClient) {
      _lastClient = client;
      // Clear guest lock when user updates token in Settings.
      _guestOrForbidden = false;
      _needsSettings = false;
    }

    final slow = _speedMode == DriveSpeedMode.slow;
    final maxLin = slow ? 0.075 : 0.15;
    final maxAng = slow ? 0.20 : 0.40;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Speed cap selector
        Row(
          children: [
            SegmentedButton<DriveSpeedMode>(
              showSelectedIcon: false,
              segments: const [
                ButtonSegment(
                  value: DriveSpeedMode.slow,
                  label: Text('Slow (50%)'),
                ),
                ButtonSegment(
                  value: DriveSpeedMode.normal,
                  label: Text('Normal'),
                ),
              ],
              selected: {_speedMode},
              onSelectionChanged: (s) {
                setState(() => _speedMode = s.first);
              },
            ),
            const Spacer(),
            Text(
              '±${maxLin.toStringAsFixed(2)} m/s · ±${maxAng.toStringAsFixed(2)} rad/s',
              style: const TextStyle(fontSize: 11, color: Color(0xFF94A3B8)),
            ),
          ],
        ),
        const SizedBox(height: 10),

        // Status / safety / guest lock banner
        if (_bannerMessage != null || !status.online)
          Container(
            margin: const EdgeInsets.only(bottom: 10),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              color: const Color(0xFF131924),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: _guestOrForbidden || _canConfirmUnplugged
                    ? const Color(0x88F59E0B)
                    : Colors.white12,
              ),
            ),
            child: Row(
              children: [
                Icon(
                  _guestOrForbidden
                      ? Icons.lock_outline
                      : Icons.warning_amber_rounded,
                  size: 18,
                  color: const Color(0xFFF59E0B),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    !status.online
                        ? 'TrackMate is offline'
                        : _bannerMessage ?? '',
                    style: const TextStyle(fontSize: 12),
                  ),
                ),
                if (_canConfirmUnplugged)
                  TextButton(
                    onPressed: _confirmUnplugged,
                    child: const Text('I unplugged it'),
                  )
                else if (_needsSettings && widget.onOpenSettings != null)
                  TextButton(
                    onPressed: widget.onOpenSettings,
                    child: const Text('Settings'),
                  ),
              ],
            ),
          ),

        // Analog joystick pad
        Expanded(
          child: Center(
            child: LayoutBuilder(
              builder: (context, constraints) {
                final size = math.min(
                  math.min(constraints.maxWidth, constraints.maxHeight),
                  260.0,
                );
                final radius = size / 2.0;
                return Opacity(
                  opacity: _canDrive ? 1.0 : 0.4,
                  child: GestureDetector(
                    key: const Key('drive_joystick'),
                    behavior: HitTestBehavior.opaque,
                    onPanStart: _canDrive
                        ? (d) => _onPanStart(d, radius)
                        : null,
                    onPanUpdate: _canDrive
                        ? (d) => _onPanUpdate(d, radius)
                        : null,
                    onPanEnd: _canDrive ? (_) => _onPanEndOrCancel() : null,
                    onPanCancel: _canDrive ? _onPanEndOrCancel : null,
                    child: SizedBox(
                      width: size,
                      height: size,
                      child: CustomPaint(
                        painter: _JoystickPainter(
                          knob: _knob,
                          active: _dragging,
                          enabled: _canDrive,
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ),

        const SizedBox(height: 8),
        Text(
          _dragging
              ? 'v=${_velocity.linear.toStringAsFixed(3)} m/s   ω=${_velocity.angular.toStringAsFixed(2)} rad/s'
              : 'Hold & drag to drive · release to stop immediately',
          textAlign: TextAlign.center,
          style: const TextStyle(fontSize: 12, color: Color(0xFF94A3B8)),
        ),
        const SizedBox(height: 12),

        // Always-visible big STOP button
        SizedBox(
          height: 54,
          child: FilledButton.icon(
            key: const Key('drive_stop_button'),
            style: FilledButton.styleFrom(
              backgroundColor: const Color(0xFFDC2626),
              foregroundColor: Colors.white,
            ),
            onPressed: status.online
                ? () {
                    HapticFeedback.heavyImpact();
                    _haltDrive(sendStop: true);
                    widget.onStop?.call();
                  }
                : null,
            icon: const Icon(Icons.stop_circle, size: 24),
            label: const Text(
              'STOP',
              style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800),
            ),
          ),
        ),
      ],
    );
  }
}

class _JoystickPainter extends CustomPainter {
  const _JoystickPainter({
    required this.knob,
    required this.active,
    required this.enabled,
  });

  final Offset knob;
  final bool active;
  final bool enabled;

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final radius = size.width / 2;

    // Outer pad
    canvas.drawCircle(
      center,
      radius - 2,
      Paint()..color = const Color(0xFF131924),
    );
    canvas.drawCircle(
      center,
      radius - 2,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2
        ..color = active ? const Color(0xFF34D399) : Colors.white24,
    );

    // Crosshairs
    final guidePaint = Paint()
      ..color = Colors.white12
      ..strokeWidth = 1;
    canvas.drawLine(
        Offset(center.dx, 14), Offset(center.dx, size.height - 14), guidePaint);
    canvas.drawLine(
        Offset(14, center.dy), Offset(size.width - 14, center.dy), guidePaint);

    // Knob
    final knobRadius = radius * 0.32;
    final knobCenter = center + Offset(knob.dx, knob.dy) * (radius - knobRadius - 6);
    canvas.drawCircle(
      knobCenter,
      knobRadius,
      Paint()
        ..color = active
            ? const Color(0xFF34D399)
            : (enabled ? const Color(0xFF38BDF8) : const Color(0xFF475569)),
    );
  }

  @override
  bool shouldRepaint(covariant _JoystickPainter oldDelegate) =>
      oldDelegate.knob != knob ||
      oldDelegate.active != active ||
      oldDelegate.enabled != enabled;
}
