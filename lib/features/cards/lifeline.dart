import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../hud/motion.dart';

/// 生命线: the validity bar on a card face. The used part is a solid line,
/// today is a pulsing dot and what is left is dashed. With ≤ 7 days left
/// the pulse speeds up and turns [warning]; with Reduce Motion it is static.
class Lifeline extends StatefulWidget {
  const Lifeline({
    super.key,
    required this.used,
    required this.daysLeft,
    required this.color,
    required this.warning,
    this.tracked = true,
  });

  /// Elapsed share of the cycle, 0..1.
  final double used;
  final int daysLeft;
  final Color color;
  final Color warning;

  /// False for cards without a deadline: a plain dashed line, no dot.
  final bool tracked;

  static const warnDays = 7;
  static const calmPeriod = Duration(milliseconds: 1800);
  static const urgentPeriod = Duration(milliseconds: 700);

  bool get urgent => tracked && daysLeft <= warnDays;
  Duration get period => urgent ? urgentPeriod : calmPeriod;

  @override
  State<Lifeline> createState() => _LifelineState();
}

class _LifelineState extends State<Lifeline>
    with SingleTickerProviderStateMixin {
  late final _pulse = AnimationController(vsync: this, duration: widget.period);

  void _sync(bool reduced) {
    _pulse.duration = widget.period;
    if (reduced || !widget.tracked) {
      _pulse
        ..stop()
        ..value = 0;
    } else {
      _pulse.repeat();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _sync(Motion.reduced(context));
  }

  @override
  void didUpdateWidget(Lifeline old) {
    super.didUpdateWidget(old);
    if (old.period != widget.period || old.tracked != widget.tracked) {
      _sync(Motion.reduced(context));
    }
  }

  @override
  void dispose() {
    _pulse.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final reduced = Motion.reduced(context);
    final color = widget.urgent ? widget.warning : widget.color;
    return SizedBox(
      height: 14,
      width: double.infinity,
      child: AnimatedBuilder(
        animation: _pulse,
        builder: (context, _) => CustomPaint(
          painter: LifelinePainter(
            used: widget.used.clamp(0.0, 1.0).toDouble(),
            color: color,
            tracked: widget.tracked,
            animating: !reduced && widget.tracked,
            pulse: _pulse.value,
          ),
        ),
      ),
    );
  }
}

class LifelinePainter extends CustomPainter {
  const LifelinePainter({
    required this.used,
    required this.color,
    required this.tracked,
    required this.animating,
    required this.pulse,
  });

  final double used;
  final Color color;
  final bool tracked;
  final bool animating;

  /// 0..1 phase of the pulse ring; 0 when static.
  final double pulse;

  @override
  void paint(Canvas canvas, Size size) {
    final y = size.height / 2;
    const r = 4.0;
    final x = tracked ? r + (size.width - 2 * r) * used : 0.0;
    final solid = Paint()
      ..color = color
      ..strokeWidth = 3
      ..strokeCap = StrokeCap.round;
    if (tracked && x > r) canvas.drawLine(Offset(0, y), Offset(x, y), solid);
    final dash = Paint()
      ..color = color.withValues(alpha: .45)
      ..strokeWidth = 2
      ..strokeCap = StrokeCap.round;
    for (var d = x + (tracked ? r + 3 : 0); d < size.width; d += 7) {
      canvas.drawLine(
          Offset(d, y), Offset(math.min(d + 3.5, size.width), y), dash);
    }
    if (!tracked) return;
    if (animating) {
      canvas.drawCircle(Offset(x, y), r + 5 * pulse,
          Paint()..color = color.withValues(alpha: .45 * (1 - pulse)));
    }
    canvas.drawCircle(Offset(x, y), r, Paint()..color = color);
    canvas.drawCircle(Offset(x, y), r - 1.8, Paint()..color = Colors.white);
  }

  @override
  bool shouldRepaint(LifelinePainter old) =>
      old.used != used ||
      old.color != color ||
      old.pulse != pulse ||
      old.animating != animating ||
      old.tracked != tracked;
}
