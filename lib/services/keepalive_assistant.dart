import 'package:intl/intl.dart';

import '../models/sim_card.dart';
import 'carrier_presets.dart';

/// A keep-alive SMS for a carrier whose rule (in [carrierPresets]) counts
/// sending one chargeable text as the keep-alive activity. The content does
/// not matter to the carrier, only that a billed SMS goes out.
class KeepAliveSmsTemplate {
  const KeepAliveSmsTemplate(
      {required this.presetId, required this.body, required this.hint});

  final String presetId;

  /// `{date}` is replaced with today's date.
  final String body;
  final String hint;

  String render(DateTime now) =>
      body.replaceAll('{date}', DateFormat('yyyy-MM-dd').format(now));
}

/// Only the presets whose rule-library action names a single SMS as
/// enough. (povo2.0 is left out: an SMS only counts once charges pass
/// ¥660 in 180 days.)
const keepAliveSmsTemplates = <KeepAliveSmsTemplate>[
  KeepAliveSmsTemplate(
      presetId: 'giffgaff',
      body: 'SIMVault keep-alive {date}',
      hint: '规则库：每 180 天内一次计费活动，发 1 条短信（约 £0.30）即可'),
  KeepAliveSmsTemplate(
      presetId: 'vodafone-uk',
      body: 'SIMVault keep-alive {date}',
      hint: '规则库：周期内一次计费活动，1 条计费短信即可'),
];

KeepAliveSmsTemplate? smsTemplateFor(SimCard card) {
  for (final t in keepAliveSmsTemplates) {
    if (t.presetId == card.carrierPresetId) return t;
  }
  return null;
}

/// `sms:` URI that opens the system SMS app with [to] and [body] filled in.
/// The body is percent-encoded (not form-encoded) so spaces don't show up
/// as `+` in SMS apps.
Uri smsUri(String to, String body) {
  final number = to.replaceAll(RegExp(r'[^\d+]'), '');
  return Uri.parse('sms:$number?body=${Uri.encodeComponent(body)}');
}

/// The 24 calendar months ending with [now]'s month, oldest first, each
/// with how many check-ins / top-ups (passport events, plus the legacy
/// keep-alive log for cards without events) fell in it.
List<({DateTime month, int count})> activityByMonth(SimCard card,
    {DateTime? now, int months = 24}) {
  final today = now ?? DateTime.now();
  final dates = <DateTime>[
    for (final e in card.events)
      if (e.type == CardEventType.checkIn || e.type == CardEventType.topUp)
        e.at,
  ];
  if (dates.isEmpty) dates.addAll(card.keepAliveLog);
  return [
    for (var i = months - 1; i >= 0; i--)
      () {
        final m = DateTime(today.year, today.month - i);
        return (
          month: m,
          count:
              dates.where((d) => d.year == m.year && d.month == m.month).length,
        );
      }()
  ];
}

/// Grace period / recovery guidance for an expired card, from its preset.
GraceInfo? graceInfoFor(SimCard card) =>
    presetById(card.carrierPresetId)?.grace;
