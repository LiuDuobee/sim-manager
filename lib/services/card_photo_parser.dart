import 'carrier_presets.dart';
import 'iccid.dart';
import 'region_catalog.dart';

/// What a photo of a SIM pack / card tray told us. Every field is a
/// suggestion for the new-card form; nothing is saved from here.
class CardPhotoResult {
  const CardPhotoResult(
      {this.phone, this.iccid, this.carrier, this.countryCode, this.presetId});

  final String? phone;
  final String? iccid;
  final String? carrier;
  final String? countryCode;
  final String? presetId;

  bool get isEmpty => phone == null && iccid == null && carrier == null;
}

/// Pulls phone number, ICCID and carrier keyword out of OCR [text].
CardPhotoResult parseCardPhotoText(String text) {
  // Line by line first: joining lines would glue a phone number's digits
  // onto the ICCID and hide it.
  final iccid = [...text.split(RegExp(r'[\r\n]+')), text]
      .map(extractIccid)
      .nonNulls
      .firstOrNull;
  final phone = _matchPhone(text, iccid);
  final carrier = _matchCarrier(text);
  // A brand sold in several countries (Vodafone…) is only evidence of
  // the catalogue's region when an international number doesn't contradict it.
  final dial = _dialCodes[carrier?.$2];
  if (carrier != null &&
      dial != null &&
      phone != null &&
      phone.startsWith('+') &&
      !phone.startsWith('+$dial')) {
    return CardPhotoResult(iccid: iccid, phone: phone, carrier: carrier.$1);
  }
  return CardPhotoResult(
    iccid: iccid,
    phone: phone,
    carrier: carrier?.$1,
    countryCode: carrier?.$2,
    presetId: carrier?.$3,
  );
}

/// Calling codes of the regions that have carrier presets.
const _dialCodes = {
  'CN': '86',
  'GB': '44',
  'HK': '852',
  'JP': '81',
  'TH': '66',
  'US': '1',
};

String? _matchPhone(String text, String? iccid) {
  final lines = text.split(RegExp(r'[\r\n]+'));
  String? best;
  final secret =
      RegExp(r'(^|[^a-z])(puk|pin)\d?([^a-z]|$)', caseSensitive: false);
  final label =
      RegExp(r'(号码|手机|电话|tel|phone|number|no\.|msisdn)', caseSensitive: false);
  final paren = RegExp(r'^\s*[(（][^)）]*[)）]');
  for (final line in lines) {
    final ms = RegExp(r'\+?\d[\d \-().]{5,18}\d').allMatches(line).toList();
    for (final (i, m) in ms.indexed) {
      // A number owns the text since the previous number (minus a
      // parenthesised note that belongs to that one) and, if it is the
      // last on the line, everything after it; otherwise only a
      // parenthesised note right after it: "12345678 (PUK)".
      final last = i == ms.length - 1;
      final before = line.substring(i == 0 ? 0 : ms[i - 1].end, m.start);
      final after = line.substring(m.end, last ? line.length : ms[i + 1].start);
      final context = '${i == 0 ? before : before.replaceFirst(paren, '')} '
          '${last ? after : paren.firstMatch(after)?.group(0) ?? ''}';
      // PUK / PIN codes are printed near the number and look just like one.
      if (secret.hasMatch(context)) continue;
      final raw = m.group(0)!;
      final digits = raw.replaceAll(RegExp(r'\D'), '');
      if (digits.length < 7 || digits.length > 15) continue;
      if (iccid != null && iccid.contains(digits)) continue;
      if (digits.startsWith('89') && digits.length >= 15) continue;
      final plus = raw.startsWith('+');
      final labelled = label.hasMatch(context);
      if (plus || labelled) return (plus ? '+' : '') + digits;
      best ??= digits;
    }
  }
  return best;
}

(String, String, String)? _matchCarrier(String text) {
  final lower = text.toLowerCase();
  for (final p in carrierPresets) {
    if (lower.contains(p.name.toLowerCase())) {
      return (p.name, p.countryCode, p.id);
    }
  }
  final regions = [...chinaRegions, ...popularRegions];
  (String, String, String)? hit;
  for (final r in regions) {
    for (final c in r.carriers) {
      final name = c.name.toLowerCase();
      if (name.length < 3 && !RegExp(r'[^\x00-\x7F]').hasMatch(name)) {
        continue;
      }
      if (!RegExp('(^|[^a-z])${RegExp.escape(name)}(\$|[^a-z])')
          .hasMatch(lower)) {
        continue;
      }
      if (hit == null || c.name.length > hit.$1.length) {
        hit = (c.name, r.code, c.presetId);
      }
    }
  }
  return hit;
}
