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
  final carrier = _matchCarrier(text);
  return CardPhotoResult(
    iccid: iccid,
    phone: _matchPhone(text, iccid),
    carrier: carrier?.$1,
    countryCode: carrier?.$2,
    presetId: carrier?.$3,
  );
}

String? _matchPhone(String text, String? iccid) {
  final lines = text.split(RegExp(r'[\r\n]+'));
  String? best;
  for (final line in lines) {
    for (final m in RegExp(r'\+?\d[\d \-().]{5,18}\d').allMatches(line)) {
      final raw = m.group(0)!;
      final digits = raw.replaceAll(RegExp(r'\D'), '');
      if (digits.length < 7 || digits.length > 15) continue;
      if (iccid != null && iccid.contains(digits)) continue;
      if (digits.startsWith('89') && digits.length >= 15) continue;
      final plus = raw.startsWith('+');
      final labelled = RegExp(r'(号码|手机|电话|tel|phone|number|no\.|msisdn)',
              caseSensitive: false)
          .hasMatch(line);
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
