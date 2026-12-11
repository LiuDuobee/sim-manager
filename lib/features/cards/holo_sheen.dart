import 'dart:math' as math;

import 'package:flutter/material.dart';

/// Instantaneous light vector for the holographic card sheen.
///
/// [x] and [y] lie in `[-1, 1]` relative to the card centre; [intensity] lies
/// in `[0, 1]` and drops to `0` at rest so idle cards incur zero paint work.
@immutable
class HoloTilt {
  const HoloTilt({
    required this.x,
    required this.y,
    required this.intensity,
  });

  static const rest = HoloTilt(x: 0, y: 0, intensity: 0);

  final double x;
  final double y;
  final double intensity;

  @override
  bool operator ==(Object other) =>
      other is HoloTilt &&
      other.x == x &&
      other.y == y &&
      other.intensity == intensity;

  @override
  int get hashCode => Object.hash(x, y, intensity);
}

/// Converts a local pointer offset inside [size] into normalised `[-1, 1]`
/// coordinates.
Offset normalizeCardPointer(Offset local, Size size) {
  if (size.width <= 0 || size.height <= 0) return Offset.zero;
  final nx = ((local.dx / size.width) * 2 - 1).clamp(-1.0, 1.0);
  final ny = ((local.dy / size.height) * 2 - 1).clamp(-1.0, 1.0);
  return Offset(nx, ny);
}

/// Computes the restrained holographic sheen vector from pointer position
/// (desktop hover / mobile drag) and 3D flip progress (`0..1`).
///
/// Never uses gyroscope or device motion sensors.
HoloTilt holoSheenFor({
  required Offset? pointerNorm,
  required double flipProgress,
}) {
  final flipSin = math.sin(flipProgress.clamp(0.0, 1.0) * math.pi).abs();
  final flipActive = flipSin > 0.015;
  final flipX = ((flipProgress * 2) - 1).clamp(-1.0, 1.0);
  if (pointerNorm == null && !flipActive) return HoloTilt.rest;
  final px = pointerNorm?.dx ?? 0.0;
  final py = pointerNorm?.dy ?? 0.0;
  final x =
      (pointerNorm != null ? px * .75 + flipX * .25 : flipX).clamp(-1.0, 1.0);
  final y = (pointerNorm != null ? py : -flipSin * .35).clamp(-1.0, 1.0);
  final pointerStrength = pointerNorm != null ? 0.82 : 0.0;
  final flipStrength = flipSin * 0.95;
  final intensity = math.max(pointerStrength, flipStrength).clamp(0.0, 1.0);
  return HoloTilt(x: x, y: y, intensity: intensity);
}

/// Restrained iridescent specular sweep clipped to the card face.
///
/// Isolated in a [RepaintBoundary] and painted with two lightweight gradients
/// (no blur, no `saveLayer`) so it never breaks the frame budget.
class HoloSheenOverlay extends StatelessWidget {
  const HoloSheenOverlay({
    super.key,
    required this.tilt,
  });

  final HoloTilt tilt;

  @override
  Widget build(BuildContext context) => RepaintBoundary(
        child: IgnorePointer(
          child: CustomPaint(
            painter: HoloSheenPainter(tilt),
          ),
        ),
      );
}

class HoloSheenPainter extends CustomPainter {
  const HoloSheenPainter(this.tilt);

  final HoloTilt tilt;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty || tilt.intensity <= 0.005) return;
    final rect = Offset.zero & size;
    final a = tilt.intensity;

    // Diagonal pearlescent foil band shifting with pointer/flip angle.
    final shift = tilt.x * 0.55 + tilt.y * 0.25;
    final sweep = Paint()
      ..shader = LinearGradient(
        begin: Alignment(-1.2 + shift, -1.0 + tilt.y * 0.4),
        end: Alignment(1.2 + shift, 1.0 + tilt.y * 0.4),
        stops: const [0.0, 0.34, 0.48, 0.56, 0.70, 1.0],
        colors: [
          Colors.transparent,
          const Color(0xFF38BDF8).withValues(alpha: 0.07 * a),
          Colors.white.withValues(alpha: 0.14 * a),
          const Color(0xFFA78BFA).withValues(alpha: 0.08 * a),
          const Color(0xFF34D399).withValues(alpha: 0.05 * a),
          Colors.transparent,
        ],
      ).createShader(rect);
    canvas.drawRect(rect, sweep);

    // Subtle specular highlight following the pointer.
    final glow = Paint()
      ..shader = RadialGradient(
        center: Alignment(tilt.x * 0.75, tilt.y * 0.75),
        radius: 0.85,
        colors: [
          Colors.white.withValues(alpha: 0.10 * a),
          Colors.transparent,
        ],
      ).createShader(rect);
    canvas.drawRect(rect, glow);
  }

  @override
  bool shouldRepaint(HoloSheenPainter oldDelegate) => oldDelegate.tilt != tilt;
}
