import 'package:flutter/material.dart';

import '../../models/sim_card.dart';
import 'hud_theme.dart';
import 'motion.dart';

/// True when [card] already received a keep-alive check-in today.
bool isCheckedInToday(SimCard card, {DateTime? now}) {
  final last = card.lastKeepAliveDate;
  if (last == null) return false;
  return dateOnly(last) == dateOnly(now ?? DateTime.now());
}

/// Check-in button whose shape expresses state (M3 Expressive shape morphing):
/// - Pending (`checkedIn == false`): calm rounded rectangle.
/// - Checked in (`checkedIn == true`): morphs on a spatial spring into a full
///   capsule with a checkmark icon; colour settles on an effects spring
///   (critically damped, no overshoot).
class CheckInMorphButton extends StatelessWidget {
  const CheckInMorphButton({
    super.key,
    required this.checkedIn,
    required this.onTap,
    this.label = '保号打卡',
    this.checkedLabel = '已打卡',
    this.color,
    this.hero = false,
  });

  final bool checkedIn;
  final VoidCallback onTap;
  final String label;
  final String checkedLabel;
  final Color? color;

  /// Hero variant used on the Home nearest-deadline panel (48dp touch target,
  /// filled tonal surface).
  final bool hero;

  static const double pendingRadiusHero = 12.0;
  static const double pendingRadiusCard = 8.0;
  static const double checkedRadius = 24.0;

  double get targetRadius => checkedIn
      ? checkedRadius
      : (hero ? pendingRadiusHero : pendingRadiusCard);

  @override
  Widget build(BuildContext context) {
    final compact = Hud.isCompact(context);
    final h = context.hud;
    final accent = color ?? h.emerald;
    final fg =
        checkedIn ? (hero ? h.onAccent : accent) : (hero ? h.fg : accent);
    final bg = checkedIn
        ? (hero ? accent : accent.withValues(alpha: .22))
        : (hero
            ? h.sky.withValues(alpha: h.isDark ? .20 : .14)
            : Colors.black.withValues(alpha: .35));
    final borderColor = checkedIn
        ? accent
        : (hero ? h.sky.withValues(alpha: .45) : accent.withValues(alpha: .35));

    return Semantics(
      button: true,
      label: checkedIn ? checkedLabel : label,
      child: TweenAnimationBuilder<double>(
        tween: Tween<double>(end: targetRadius),
        duration: Motion.of(context, Motion.short),
        curve: Motion.spatialFastCurve,
        builder: (context, radius, _) {
          final br = BorderRadius.circular(radius);
          final body = AnimatedContainer(
            duration: Motion.of(context, Motion.micro),
            curve: Motion.effectsFastCurve,
            constraints: hero
                ? const BoxConstraints(
                    minWidth: Hud.minTap, minHeight: Hud.minTap)
                : null,
            padding: hero
                ? const EdgeInsets.symmetric(horizontal: 16, vertical: 10)
                : EdgeInsets.symmetric(
                    horizontal: compact ? 12 : 10, vertical: compact ? 8 : 5),
            decoration: BoxDecoration(
              color: bg,
              borderRadius: br,
              border:
                  Border.all(color: borderColor, width: checkedIn ? 1.4 : 1),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                if (checkedIn) ...[
                  Icon(Icons.check_rounded,
                      size: hero ? 17 : (compact ? 14 : 13), color: fg),
                  const SizedBox(width: 4),
                ],
                Text(
                  checkedIn ? checkedLabel : label,
                  style: TextStyle(
                    fontSize: hero ? 13.5 : (compact ? 12 : 11),
                    fontWeight: hero ? FontWeight.w800 : FontWeight.w700,
                    color: fg,
                  ),
                ),
              ],
            ),
          );
          final interactive = InkWell(
            onTap: onTap,
            borderRadius: br,
            child: hero ? body : TapTarget(enabled: compact, child: body),
          );
          return hero ? Pressable(child: interactive) : interactive;
        },
      ),
    );
  }
}

/// Filter chip with M3 Expressive shape morphing:
/// - Unselected: quiet rounded rectangle (`radius = 8`).
/// - Selected: morphs on a spatial spring to a capsule (`radius = 24`);
///   surface & border colours transition on an effects spring (no overshoot).
class MorphFilterChip extends StatelessWidget {
  const MorphFilterChip({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
    this.color,
    this.compact = false,
  });

  final String label;
  final bool selected;
  final VoidCallback? onTap;
  final Color? color;
  final bool compact;

  static const double unselectedRadius = 8.0;
  static const double selectedRadius = 24.0;

  double get targetRadius => selected ? selectedRadius : unselectedRadius;

  @override
  Widget build(BuildContext context) {
    final h = context.hud;
    final accent = color ?? h.sky;
    final bg =
        selected ? accent.withValues(alpha: h.isDark ? .24 : .16) : h.well;
    final border = selected ? accent : h.wellEdge;
    final fg = selected ? accent : h.fg;

    return Semantics(
      button: true,
      selected: selected,
      label: label,
      child: TweenAnimationBuilder<double>(
        tween: Tween<double>(end: targetRadius),
        duration: Motion.of(context, Motion.short),
        curve: Motion.spatialFastCurve,
        builder: (context, radius, _) {
          final br = BorderRadius.circular(radius);
          return InkWell(
            borderRadius: br,
            onTap: onTap,
            child: AnimatedContainer(
              duration: Motion.of(context, Motion.micro),
              curve: Motion.effectsFastCurve,
              padding: EdgeInsets.symmetric(
                horizontal: compact ? 10 : 12,
                vertical: compact ? 5 : 7,
              ),
              decoration: BoxDecoration(
                color: bg,
                borderRadius: br,
                border: Border.all(color: border, width: selected ? 1.3 : 1),
              ),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                if (selected) ...[
                  Icon(Icons.check_rounded, size: compact ? 13 : 14, color: fg),
                  const SizedBox(width: 4),
                ],
                Text(
                  label,
                  style: TextStyle(
                    fontSize: compact ? 11 : 12.5,
                    fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                    color: fg,
                  ),
                ),
              ]),
            ),
          );
        },
      ),
    );
  }
}
