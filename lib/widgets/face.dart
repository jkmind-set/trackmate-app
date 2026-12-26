/// Expressive robot face, matching rasp-display's discrete SVG moods.
///
/// Redraws only when mood / gaze / blink changes to save battery.
/// Blinks every ~4.5 s on open-eye moods.
library;

import 'dart:async';
import 'dart:math' as math;

// ignore: deprecated_member_use
import 'package:flutter/material.dart';

class RobotFace extends StatefulWidget {
  const RobotFace({
    super.key,
    required this.mood,
    this.angularZ = 0,
  });

  /// idle | navigating | exploring | recovering | arrived | sleepy |
  /// charging | offline
  final String mood;

  /// Yaw rate from the bridge (ROS: +angularZ = turning left, -angularZ = right).
  final double angularZ;

  @override
  State<RobotFace> createState() => _RobotFaceState();
}

class _RobotFaceState extends State<RobotFace> {
  bool _blinking = false;
  Timer? _blinkTimer;
  Timer? _unblinkTimer;

  bool get _blinkMood =>
      widget.mood == 'idle' ||
      widget.mood == 'navigating' ||
      widget.mood == 'exploring';

  @override
  void initState() {
    super.initState();
    _scheduleBlink();
  }

  @override
  void didUpdateWidget(RobotFace old) {
    super.didUpdateWidget(old);
    if (old.mood != widget.mood) _scheduleBlink();
  }

  void _scheduleBlink() {
    _blinkTimer?.cancel();
    _unblinkTimer?.cancel();
    if (!_blinkMood) {
      if (_blinking) setState(() => _blinking = false);
      return;
    }
    _blinkTimer = Timer(const Duration(milliseconds: 4500), () {
      if (!mounted) return;
      setState(() => _blinking = true);
      _unblinkTimer = Timer(const Duration(milliseconds: 170), () {
        if (!mounted) return;
        setState(() => _blinking = false);
        _scheduleBlink();
      });
    });
  }

  @override
  void dispose() {
    _blinkTimer?.cancel();
    _unblinkTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // ROS angular_z > 0 turns left (CCW) -> negative screen X; < 0 turns right -> +X.
    final look = (-widget.angularZ * 2).clamp(-1.0, 1.0);
    return CustomPaint(
      painter: _FacePainter(
        mood: widget.mood,
        lookDir: look,
        blinking: _blinking,
      ),
      size: const Size(double.infinity, 175),
    );
  }
}

class _FacePainter extends CustomPainter {
  _FacePainter({
    required this.mood,
    required this.lookDir,
    required this.blinking,
  });

  final String mood;
  final double lookDir;
  final bool blinking;

  static const _bg = Color(0xFF090C12);
  static const _sky = Color(0xFF38BDF8);
  static const _emerald = Color(0xFF34D399);
  static const _amber = Color(0xFFF59E0B);
  static const _gold = Color(0xFFFBBF24);
  static const _slate = Color(0xFF475569);

  @override
  void paint(Canvas canvas, Size size) {
    final cx = size.width / 2;
    final cy = size.height / 2;
    final eyeW = math.min(size.width * 0.18, 76.0);
    final sep = eyeW * 1.05;
    final leftX = cx - sep;
    final rightX = cx + sep;
    final dx = lookDir * eyeW * 0.25;

    if (mood == 'offline') {
      final linePaint = Paint()
        ..color = _slate
        ..strokeWidth = 9
        ..strokeCap = StrokeCap.round;
      canvas.drawLine(
          Offset(leftX - eyeW * 0.45, cy), Offset(leftX + eyeW * 0.45, cy), linePaint);
      canvas.drawLine(Offset(rightX - eyeW * 0.45, cy),
          Offset(rightX + eyeW * 0.45, cy), linePaint);
      _drawText(canvas, 'zZ', Offset(rightX + eyeW * 0.55, cy - eyeW * 0.65), _slate, 20);
      return;
    }

    if (mood == 'arrived') {
      final arcPaint = Paint()
        ..color = _emerald
        ..style = PaintingStyle.stroke
        ..strokeWidth = 10
        ..strokeCap = StrokeCap.round;
      for (final x in [leftX, rightX]) {
        final path = Path()
          ..moveTo(x - eyeW * 0.48, cy + eyeW * 0.14)
          ..quadraticBezierTo(x, cy - eyeW * 0.48, x + eyeW * 0.48, cy + eyeW * 0.14);
        canvas.drawPath(path, arcPaint);
      }
      final smile = Path()
        ..moveTo(cx - eyeW * 0.28, cy + eyeW * 0.55)
        ..quadraticBezierTo(cx, cy + eyeW * 0.78, cx + eyeW * 0.28, cy + eyeW * 0.55);
      canvas.drawPath(
        smile,
        Paint()
          ..color = _emerald.withValues(alpha: 0.85)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 5
          ..strokeCap = StrokeCap.round,
      );
      return;
    }

    if (mood == 'charging') {
      final arcPaint = Paint()
        ..color = _emerald
        ..style = PaintingStyle.stroke
        ..strokeWidth = 10
        ..strokeCap = StrokeCap.round;
      for (final x in [leftX, rightX]) {
        final path = Path()
          ..moveTo(x - eyeW * 0.46, cy + eyeW * 0.1)
          ..quadraticBezierTo(x, cy - eyeW * 0.28, x + eyeW * 0.46, cy + eyeW * 0.1);
        canvas.drawPath(path, arcPaint);
      }
      final smile = Path()
        ..moveTo(cx - eyeW * 0.22, cy + eyeW * 0.5)
        ..quadraticBezierTo(cx, cy + eyeW * 0.66, cx + eyeW * 0.22, cy + eyeW * 0.5);
      canvas.drawPath(
        smile,
        Paint()
          ..color = _emerald.withValues(alpha: 0.8)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 4.5
          ..strokeCap = StrokeCap.round,
      );
      // Crisp golden lightning bolt to the right (matching rasp-display)
      final bx = rightX + eyeW * 0.72;
      final by = cy - eyeW * 0.55;
      final bolt = Path()
        ..moveTo(bx + 8, by)
        ..lineTo(bx - 10, by + 34)
        ..lineTo(bx + 4, by + 34)
        ..lineTo(bx - 4, by + 66)
        ..lineTo(bx + 20, by + 26)
        ..lineTo(bx + 5, by + 26)
        ..close();
      canvas.drawPath(bolt, Paint()..color = _gold);
      return;
    }

    if (mood == 'sleepy') {
      final halfPaint = Paint()..color = _amber;
      final lidPaint = Paint()
        ..color = _gold
        ..strokeWidth = 5
        ..strokeCap = StrokeCap.round;
      for (final x in [leftX, rightX]) {
        final rect = Rect.fromCenter(center: Offset(x, cy), width: eyeW, height: eyeW * 0.72);
        canvas.drawArc(rect, 0, math.pi, true, halfPaint);
        canvas.drawLine(Offset(x - eyeW * 0.52, cy), Offset(x + eyeW * 0.52, cy), lidPaint);
      }
      _drawText(canvas, 'zZ', Offset(rightX + eyeW * 0.55, cy - eyeW * 0.65), _amber, 20);
      return;
    }

    if (mood == 'recovering') {
      final p = Paint()..color = _amber;
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromCenter(center: Offset(leftX + dx, cy - 2), width: eyeW, height: eyeW),
          Radius.circular(eyeW * 0.3),
        ),
        p,
      );
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromCenter(center: Offset(rightX + dx, cy + 8), width: eyeW, height: eyeW * 0.6),
          Radius.circular(eyeW * 0.26),
        ),
        p,
      );
      _drawText(canvas, '?', Offset(rightX + eyeW * 0.58, cy - eyeW * 0.7), _gold, 28);
      return;
    }

    if (blinking) {
      final color = mood == 'exploring' ? _emerald : _sky;
      final blinkPaint = Paint()
        ..color = color
        ..strokeWidth = 10
        ..strokeCap = StrokeCap.round;
      canvas.drawLine(Offset(leftX + dx - eyeW * 0.48, cy),
          Offset(leftX + dx + eyeW * 0.48, cy), blinkPaint);
      canvas.drawLine(Offset(rightX + dx - eyeW * 0.48, cy),
          Offset(rightX + dx + eyeW * 0.48, cy), blinkPaint);
      return;
    }

    if (mood == 'exploring') {
      final p = Paint()..color = _emerald;
      final pupil = Paint()..color = const Color(0xFF064E3B);
      final glint = Paint()..color = const Color(0xFFD1FAE5);
      for (final x in [leftX, rightX]) {
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromCenter(center: Offset(x + dx, cy), width: eyeW * 1.04, height: eyeW * 1.12),
            Radius.circular(eyeW * 0.34),
          ),
          p,
        );
        canvas.drawCircle(Offset(x + dx * 1.4, cy - 2), eyeW * 0.19, pupil);
        canvas.drawCircle(Offset(x + dx * 1.4 + 5, cy - 7), eyeW * 0.07, glint);
      }
      return;
    }

    // Idle & Navigating: sky-blue rounded eyes with specular highlight
    final eyePaint = Paint()..color = _sky;
    final glintPaint = Paint()..color = const Color(0xFFE0F2FE).withValues(alpha: 0.7);
    final eyeH = mood == 'navigating' ? eyeW : eyeW * 1.05;

    for (final x in [leftX, rightX]) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromCenter(center: Offset(x + dx, cy), width: eyeW, height: eyeH),
          Radius.circular(eyeW * 0.32),
        ),
        eyePaint,
      );
      canvas.drawCircle(Offset(x + dx + eyeW * 0.18, cy - eyeH * 0.2), eyeW * 0.11, glintPaint);
    }

    // Subtle determined brow angle while navigating
    if (mood == 'navigating') {
      final browPaint = Paint()..color = _bg;
      final topY = cy - eyeH / 2 - 4;
      final leftBrow = Path()
        ..moveTo(leftX + dx - eyeW * 0.55, topY)
        ..lineTo(leftX + dx + eyeW * 0.55, topY + 16)
        ..lineTo(leftX + dx + eyeW * 0.55, topY - 4)
        ..close();
      final rightBrow = Path()
        ..moveTo(rightX + dx + eyeW * 0.55, topY)
        ..lineTo(rightX + dx - eyeW * 0.55, topY + 16)
        ..lineTo(rightX + dx - eyeW * 0.55, topY - 4)
        ..close();
      canvas.drawPath(leftBrow, browPaint);
      canvas.drawPath(rightBrow, browPaint);
    }
  }

  void _drawText(Canvas canvas, String text, Offset pos, Color color, double size) {
    final tp = TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(color: color, fontSize: size, fontWeight: FontWeight.w800),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    tp.paint(canvas, pos);
  }

  @override
  bool shouldRepaint(_FacePainter old) =>
      old.mood != mood || old.lookDir != lookDir || old.blinking != blinking;
}
