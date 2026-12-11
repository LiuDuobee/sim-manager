import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'hud_theme.dart';

/// Dot-matrix globe & Bento corner-bracket illustration shared by every empty
/// state in SIMVault so no screen looks foreign or hits a dead end.
class DotGlobeIllustration extends StatelessWidget {
  const DotGlobeIllustration({
    super.key,
    this.size = 96,
    this.accent,
  });

  final double size;
  final Color? accent;

  @override
  Widget build(BuildContext context) {
    final h = context.hud;
    return SizedBox.square(
      dimension: size,
      child: CustomPaint(
        painter: _DotGlobePainter(
          accent: accent ?? h.sky,
          dotColor: h.muted.withValues(alpha: h.isDark ? .45 : .55),
          ringColor: h.line,
        ),
      ),
    );
  }
}

class _DotGlobePainter extends CustomPainter {
  const _DotGlobePainter({
    required this.accent,
    required this.dotColor,
    required this.ringColor,
  });

  final Color accent;
  final Color dotColor;
  final Color ringColor;

  @override
  void paint(Canvas canvas, Size size) {
    final cx = size.width / 2;
    final cy = size.height / 2;
    final r = math.min(cx, cy) * 0.72;

    // Subtle Bento corner brackets framing the dot-matrix globe.
    final bracketLen = size.width * 0.14;
    final pad = size.width * 0.06;
    final bracket = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.4
      ..strokeCap = StrokeCap.round
      ..color = accent.withValues(alpha: .42);

    void corner(Offset p, double dx, double dy) {
      canvas.drawPath(
        Path()
          ..moveTo(p.dx + dx * bracketLen, p.dy)
          ..lineTo(p.dx, p.dy)
          ..lineTo(p.dx, p.dy + dy * bracketLen),
        bracket,
      );
    }

    corner(Offset(pad, pad), 1, 1);
    corner(Offset(size.width - pad, pad), -1, 1);
    corner(Offset(pad, size.height - pad), 1, -1);
    corner(Offset(size.width - pad, size.height - pad), -1, -1);

    // Outer meridian rim.
    canvas.drawCircle(
      Offset(cx, cy),
      r,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1
        ..color = accent.withValues(alpha: .26),
    );

    // Orthographic dot-matrix latitude/longitude points.
    final dotPaint = Paint()..style = PaintingStyle.fill;
    final dotRadius = math.max(1.1, size.width * 0.015);
    for (var latDeg = -60; latDeg <= 60; latDeg += 20) {
      final lat = latDeg * math.pi / 180;
      final cosLat = math.cos(lat);
      final sinLat = math.sin(lat);
      final step = latDeg.abs() >= 60 ? 36 : 24;
      for (var lonDeg = -72; lonDeg <= 72; lonDeg += step) {
        final lon = lonDeg * math.pi / 180;
        final z = cosLat * math.cos(lon);
        if (z <= 0.05) continue;
        final x = cx + r * cosLat * math.sin(lon);
        final y = cy - r * sinLat;
        final highlight = (latDeg == 20 && lonDeg == 24) ||
            (latDeg == 0 && lonDeg == -24) ||
            (latDeg == -20 && lonDeg == 0);
        dotPaint.color = highlight
            ? accent.withValues(alpha: .85)
            : dotColor.withValues(alpha: (.35 + .65 * z).clamp(0.0, 1.0));
        canvas.drawCircle(
          Offset(x, y),
          highlight ? dotRadius * 1.45 : dotRadius,
          dotPaint,
        );
      }
    }

    // Tilted Bento telemetry arc.
    canvas.save();
    canvas.translate(cx, cy);
    canvas.rotate(-0.28);
    canvas.drawOval(
      Rect.fromCenter(center: Offset.zero, width: r * 2.35, height: r * 0.72),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1
        ..color = ringColor,
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(_DotGlobePainter old) =>
      old.accent != accent ||
      old.dotColor != dotColor ||
      old.ringColor != ringColor;
}

/// Unified empty-state view in the dot-matrix globe / Bento visual language:
/// illustration + one-sentence guidance + direct primary action so no page is
/// ever a dead end.
class HudEmptyState extends StatelessWidget {
  const HudEmptyState({
    super.key,
    required this.title,
    required this.message,
    this.primaryLabel,
    this.onPrimary,
    this.primaryKey,
    this.primaryIcon = Icons.add,
    this.secondaryActions = const [],
    this.compact = false,
    this.accent,
  });

  final String title;
  final String message;
  final String? primaryLabel;
  final VoidCallback? onPrimary;
  final Key? primaryKey;
  final IconData primaryIcon;
  final List<Widget> secondaryActions;
  final bool compact;
  final Color? accent;

  @override
  Widget build(BuildContext context) {
    final h = context.hud;
    if (compact) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 4),
        child: Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
          DotGlobeIllustration(size: 52, accent: accent),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(title,
                    style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w800,
                        color: h.fg)),
                const SizedBox(height: 2),
                Text(message,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 11.5, color: h.muted)),
                if (primaryLabel != null && onPrimary != null) ...[
                  const SizedBox(height: 6),
                  Wrap(spacing: 6, runSpacing: 4, children: [
                    TextButton.icon(
                      key: primaryKey,
                      style: TextButton.styleFrom(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 10, vertical: 4),
                        minimumSize: const Size(0, 32),
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      onPressed: onPrimary,
                      icon: Icon(primaryIcon, size: 15),
                      label: Text(primaryLabel!,
                          style: const TextStyle(fontSize: 12)),
                    ),
                    ...secondaryActions,
                  ]),
                ],
              ],
            ),
          ),
        ]),
      );
    }

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 28, horizontal: 16),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            DotGlobeIllustration(size: 104, accent: accent),
            const SizedBox(height: 14),
            Text(title,
                textAlign: TextAlign.center,
                style: TextStyle(
                    fontSize: 17, fontWeight: FontWeight.w800, color: h.fg)),
            const SizedBox(height: 6),
            Text(message,
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 13, color: h.muted)),
            if ((primaryLabel != null && onPrimary != null) ||
                secondaryActions.isNotEmpty) ...[
              const SizedBox(height: 16),
              Wrap(
                spacing: 10,
                runSpacing: 10,
                alignment: WrapAlignment.center,
                children: [
                  if (primaryLabel != null && onPrimary != null)
                    FilledButton.icon(
                      key: primaryKey,
                      onPressed: onPrimary,
                      icon: Icon(primaryIcon, size: 18),
                      label: Text(primaryLabel!),
                    ),
                  ...secondaryActions,
                ],
              ),
            ],
          ]),
        ),
      ),
    );
  }
}
