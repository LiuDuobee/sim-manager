import '../models/sim_card.dart';

/// How the vault lists cards (v3.5 卡夹).
///
/// * Cards whose deadline has passed never mix with live cards: they go to a
///   separate [VaultArrangement.expired] group, most recently expired first.
/// * Live cards follow [manualOrder] when the user has dragged one; ids the
///   order doesn't know yet (new cards) follow, soonest deadline first.
///   Without a manual order every live card is sorted by deadline, cards
///   without a deadline last.
/// * Live cards of [hereRegion] (「我现在在」) are pinned above the rest.
class VaultArrangement {
  const VaultArrangement(
      {required this.local, required this.live, required this.expired});

  final List<SimCard> local;
  final List<SimCard> live;
  final List<SimCard> expired;

  /// Pinned local cards, then the other live cards.
  List<SimCard> get active => [...local, ...live];
}

bool isExpired(SimCard c, {DateTime? now}) =>
    c.hasDeadline && c.daysRemaining(now: now) < 0;

int compareByDeadline(SimCard a, SimCard b) {
  if (a.hasDeadline != b.hasDeadline) return a.hasDeadline ? -1 : 1;
  if (!a.hasDeadline) return 0;
  return a.effectiveDeadline.compareTo(b.effectiveDeadline);
}

VaultArrangement arrangeVault(List<SimCard> cards,
    {List<String>? manualOrder, String? hereRegion, DateTime? now}) {
  final expired = [
    for (final c in cards)
      if (isExpired(c, now: now)) c
  ]..sort((a, b) => b.effectiveDeadline.compareTo(a.effectiveDeadline));
  final live = [
    for (final c in cards)
      if (!isExpired(c, now: now)) c
  ];
  if (manualOrder == null) {
    _stableSort(live, compareByDeadline);
  } else {
    final index = {for (final (i, id) in manualOrder.indexed) id: i};
    _stableSort(live, (a, b) {
      final ia = index[a.id], ib = index[b.id];
      if (ia != null && ib != null) return ia.compareTo(ib);
      if (ia != null) return -1;
      if (ib != null) return 1;
      return compareByDeadline(a, b);
    });
  }
  final here = hereRegion?.toUpperCase();
  bool isLocal(SimCard c) =>
      here != null && c.countryCode.toUpperCase() == here;
  return VaultArrangement(
    local: [
      for (final c in live)
        if (isLocal(c)) c
    ],
    live: [
      for (final c in live)
        if (!isLocal(c)) c
    ],
    expired: expired,
  );
}

/// Moves [dragged] to the slot of [target] in [order] (before it when
/// dragging upward, after it when dragging downward).
List<String> moveInOrder(List<String> order, String dragged, String target) {
  if (dragged == target) return order;
  final from = order.indexOf(dragged);
  final to = order.indexOf(target);
  if (from < 0 || to < 0) return order;
  final next = [...order]..removeAt(from);
  next.insert(to, dragged);
  return next;
}

void _stableSort<T>(List<T> list, int Function(T, T) compare) {
  final indexed = [for (final (i, e) in list.indexed) (i, e)]..sort((a, b) {
      final c = compare(a.$2, b.$2);
      return c != 0 ? c : a.$1.compareTo(b.$1);
    });
  for (var i = 0; i < list.length; i++) {
    list[i] = indexed[i].$2;
  }
}
