import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../models/sim_card.dart';

/// Compact per-card entry serialized into the Android home-screen widget
/// local snapshot.
@immutable
class WidgetCardEntry {
  const WidgetCardEntry({
    required this.id,
    required this.carrier,
    required this.tail4,
    required this.days,
    required this.deadline,
    required this.tier,
  });

  final String id;
  final String carrier;
  final String tail4;
  final int days;

  /// ISO-8601 date (`YYYY-MM-DD`) so the native widget can recompute live
  /// remaining days across midnight even without launching Flutter.
  final String deadline;
  final String tier;

  Map<String, Object?> toJson() => {
        'id': id,
        'carrier': carrier,
        'tail4': tail4,
        'days': days,
        'deadline': deadline,
        'tier': tier,
      };

  static WidgetCardEntry? fromJson(Map<String, dynamic> j) {
    final id = j['id'];
    final carrier = j['carrier'];
    final tail4 = j['tail4'];
    final days = j['days'];
    final deadline = j['deadline'];
    final tier = j['tier'];
    if (id is! String ||
        carrier is! String ||
        tail4 is! String ||
        days is! int ||
        deadline is! String ||
        tier is! String) {
      return null;
    }
    return WidgetCardEntry(
      id: id,
      carrier: carrier,
      tail4: tail4,
      days: days,
      deadline: deadline,
      tier: tier,
    );
  }
}

/// Extracts the last 4 digits of a phone number for widget display, or `'—'`
/// when no digits are recorded.
String phoneTail4(String phoneNumber) {
  final digits = phoneNumber.replaceAll(RegExp(r'\D'), '');
  if (digits.isEmpty) return '—';
  return digits.length <= 4 ? digits : digits.substring(digits.length - 4);
}

String _isoDate(DateTime d) {
  final dd = dateOnly(d);
  final y = dd.year.toString().padLeft(4, '0');
  final m = dd.month.toString().padLeft(2, '0');
  final day = dd.day.toString().padLeft(2, '0');
  return '$y-$m-$day';
}

/// Selects the [limit] (default 3) tracked cards with the nearest deadlines.
List<WidgetCardEntry> buildWidgetSnapshot(
  List<SimCard> cards, {
  DateTime? now,
  int limit = 3,
}) {
  final ref = now ?? DateTime.now();
  final tracked = cards.where((c) => c.hasDeadline).toList()
    ..sort((a, b) {
      final cmp = a.effectiveDeadline.compareTo(b.effectiveDeadline);
      return cmp != 0 ? cmp : a.id.compareTo(b.id);
    });
  return [
    for (final c in tracked.take(limit))
      WidgetCardEntry(
        id: c.id,
        carrier: c.carrierName,
        tail4: phoneTail4(c.phoneNumber),
        days: c.daysRemaining(now: ref),
        deadline: _isoDate(c.effectiveDeadline),
        tier: c.urgency(now: ref).code,
      ),
  ];
}

/// Encodes the local widget snapshot JSON written to Android SharedPreferences.
String encodeWidgetSnapshot(
  List<SimCard> cards, {
  DateTime? now,
  int limit = 3,
}) {
  final ref = now ?? DateTime.now();
  final items = buildWidgetSnapshot(cards, now: ref, limit: limit);
  return jsonEncode({
    'version': 1,
    'updatedAt': _isoDate(ref),
    'items': [for (final e in items) e.toJson()],
  });
}

/// Bridge to the native Android `SimVaultWidgetProvider` via `MethodChannel`.
///
/// Silently no-ops on non-Android platforms and in unit/widget tests where no
/// native handler is registered.
class HomeWidgetBridge {
  HomeWidgetBridge({
    MethodChannel? channel,
    bool? enabled,
  })  : _channel = channel ?? const MethodChannel(channelName),
        _enabled = enabled ??
            (!kIsWeb && defaultTargetPlatform == TargetPlatform.android);

  static const channelName = 'simvault/widget';

  final MethodChannel _channel;
  final bool _enabled;

  Future<void> sync(List<SimCard> cards, {DateTime? now}) async {
    if (!_enabled) return;
    final payload = encodeWidgetSnapshot(cards, now: now);
    try {
      await _channel.invokeMethod<void>('updateSnapshot', {'json': payload});
    } on MissingPluginException {
      // Running in tests or on a host without the Android widget channel.
    } on PlatformException {
      // Never block card persistence on a widget refresh failure.
    }
  }

  Future<String?> consumeInitialCardId() async {
    if (!_enabled) return null;
    try {
      return await _channel.invokeMethod<String>('initialCardId');
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  void listenOpenCard(void Function(String cardId) onCard) {
    if (!_enabled) return;
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'openCard' && call.arguments is String) {
        onCard(call.arguments as String);
      }
    });
  }

  void dispose() {
    if (!_enabled) return;
    _channel.setMethodCallHandler(null);
  }
}
