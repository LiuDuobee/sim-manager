import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../features/bento/estk_matrix.dart';
import '../features/bento/medium_scope.dart';
import '../features/cards/flip_sim_card.dart';
import '../features/cards/sms_renewal_page.dart';
import '../features/globe/atlas_globe.dart';
import '../features/globe/globe_controller.dart';
import '../features/globe/topojson.dart';
import '../features/hud/empty_state.dart';
import '../features/hud/hud_stage.dart';
import '../features/cards/brand.dart';
import '../features/cards/region_flag.dart';
import '../features/hud/hud_theme.dart';
import '../features/hud/motion.dart';
import '../features/hud/shape_controls.dart';
import '../features/settings/theme_mode.dart';
import '../features/settings/update_ui.dart';
import '../models/medium.dart';
import '../models/sim_card.dart';
import '../services/estk_slots.dart';
import '../services/file_export.dart';
import '../services/ics_export.dart';
import '../services/seed_cards.dart';
import '../services/sim_repository.dart';
import '../services/time_river.dart';
import '../services/region_catalog.dart';
import '../services/vault_order.dart';
import '../services/widget_snapshot.dart';
import '../services/update/update_logic.dart';
import '../services/update/update_services.dart';
import 'media_page.dart';
import 'backup_page.dart';
import 'form_pickers.dart';
import 'sim_form_page.dart';

class HomePage extends StatefulWidget {
  const HomePage({
    super.key,
    this.repository,
    this.atlasLoader,
    this.updates,
    this.widgetBridge,
  });

  final SimRepository? repository;
  final Future<List<GeoCountry>> Function()? atlasLoader;

  /// Checks GitHub Releases once a day on launch when set.
  final UpdateServices? updates;

  /// Android home-screen widget snapshot & deep-link bridge.
  final HomeWidgetBridge? widgetBridge;

  @override
  State<HomePage> createState() => _HomePageState();

  /// Card ids in the order last dragged (long-press); absent = by deadline.
  static const manualOrderPrefsKey = 'simvault.manualOrder';

  /// ISO-2 region chosen in 「我现在在」; absent = none.
  static const hereRegionPrefsKey = 'simvault.hereRegion';
}

class _HomePageState extends State<HomePage> {
  late final SimRepository _repo = widget.repository ?? SimRepository();
  late final HomeWidgetBridge _widgetBridge =
      widget.widgetBridge ?? HomeWidgetBridge();
  String? _pendingWidgetCardId;
  final _globe = GlobeController();
  final _search = TextEditingController();
  final _mobileScroll = ScrollController();
  final _sectionKeys = List.generate(3, (_) => GlobalKey());
  int _section = 0;

  List<SimCard> _cards = [];
  List<SimCard> _archive = [];
  bool _archiveOpen = false;
  bool _stackMode = false;
  String? _stackOpen;
  bool _loading = true;
  List<GeoCountry>? _countries;
  String? _atlasError;
  MediaType? _mediaFilter;
  String? _country;
  int? _slot;
  List<Medium> _media = const [legacyEstkMedium];
  String _mediumSel = legacyMediumId;
  double _topBarHeight = 64;
  String? _tag;
  PlanType? _planFilter;
  CardKind? _kindFilter;
  String? _focused;
  bool _maskNumbers = false;
  List<String>? _manualOrder;
  String? _hereRegion;
  int _vaultPage = 0;
  double _pagerDrag = 0;
  final _cardKeys = <String, GlobalKey>{};
  final _desktopScroll = ScrollController();

  static const privacyPrefsKey = 'simvault.maskNumbers';

  UpdateServices? _platformUpdates;
  UpdateServices get _updates =>
      widget.updates ?? (_platformUpdates ??= UpdateServices.platform());
  late final Future<String> _version =
      _updates.checker.currentVersion().catchError((Object _) => '');

  @override
  void initState() {
    super.initState();
    _repo.load().then((cards) async {
      final archive = await _repo.loadArchive();
      final media = await _repo.loadMedia();
      if (!mounted) return;
      final ids = {for (final c in cards) c.id};
      setState(() {
        _cards = cards;
        // A card in both lists (interrupted archive write) stays in the vault.
        _archive = archive.where((a) => !ids.contains(a.id)).toList();
        _media = reconcileMedia(media, [...cards, ...archive]);
        _mediumSel = _media.first.id;
        _loading = false;
      });
      final errors = _repo.lastLoadErrors;
      if (errors.isNotEmpty) {
        _toast('已拦截 ${errors.length} 张非法卡片（${errors.first}），'
            '原始记录已隔离保存，未写入卡库');
      }
      _widgetBridge.sync(cards);
      final pending = _pendingWidgetCardId;
      if (pending != null) {
        _pendingWidgetCardId = null;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _openWidgetCard(pending);
        });
      }
    });
    _widgetBridge.listenOpenCard(_openWidgetCard);
    _widgetBridge.consumeInitialCardId().then((id) {
      if (id != null && mounted) _openWidgetCard(id);
    });
    SharedPreferences.getInstance().then((p) {
      final v = p.getBool(privacyPrefsKey) ?? false;
      final order = p.getStringList(HomePage.manualOrderPrefsKey);
      final here = p.getString(HomePage.hereRegionPrefsKey);
      if (mounted) {
        setState(() {
          _maskNumbers = v;
          _manualOrder = order;
          _hereRegion = here;
        });
      }
    });
    if (widget.updates != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _autoCheckUpdate());
    }
    (widget.atlasLoader ?? loadWorldAtlas)().then(
      (c) => mounted ? setState(() => _countries = c) : null,
      onError: (Object e) =>
          mounted ? setState(() => _atlasError = '地理数据加载失败: $e') : null,
    );
  }

  @override
  void dispose() {
    _widgetBridge.dispose();
    _globe.dispose();
    _search.dispose();
    _mobileScroll.dispose();
    _desktopScroll.dispose();
    super.dispose();
  }

  void _openWidgetCard(String cardId) {
    if (_loading) {
      _pendingWidgetCardId = cardId;
      return;
    }
    final target = _cards.where((c) => c.id == cardId).firstOrNull;
    if (target == null) return;
    Navigator.of(context).popUntil((route) => route.isFirst);
    _focusCard(target);
  }

  Medium get _selectedMedium =>
      _media.firstWhere((m) => m.id == _mediumSel, orElse: () => _media.first);

  EstkSlotLayout get _layout => layoutMediumSlots(_selectedMedium, _cards);

  String _mediumName(SimCard c) {
    final id = c.resolvedMediumId;
    return _media.where((m) => m.id == id).firstOrNull?.name ?? 'eSTK';
  }

  Future<void> _manageMedia() async {
    final next = await Navigator.of(context).push<List<Medium>>(
        MaterialPageRoute(
            builder: (_) =>
                MediaPage(media: _media, cards: [..._cards, ..._archive])));
    if (next == null || !mounted) return;
    try {
      await _repo.saveMedia(next);
    } on Object catch (e) {
      _toast('保存失败，载体列表未改动: $e');
      return;
    }
    setState(() {
      _media = next;
      if (!next.any((m) => m.id == _mediumSel)) _mediumSel = next.first.id;
      _slot = null;
    });
  }

  List<SimCard> get _filtered {
    final q = _search.text.trim().toLowerCase();
    final slotCard = _slot == null ? null : _layout.slots[_slot];
    return _cards.where((c) {
      if (_mediaFilter != null && c.mediaType != _mediaFilter) return false;
      if (_country != null && c.countryCode != _country) return false;
      if (slotCard != null && slotCard.id != c.id) return false;
      if (_tag != null && !c.tags.contains(_tag)) return false;
      if (_planFilter != null && c.planType != _planFilter) return false;
      if (_kindFilter != null && c.kind != _kindFilter) return false;
      if (q.isEmpty) return true;
      return [
        c.carrierName,
        c.phoneNumber,
        c.planName,
        c.hostName,
        ...c.boundServices
      ].any((s) => s.toLowerCase().contains(q));
    }).toList();
  }

  VaultArrangement _arrange(List<SimCard> cards) =>
      arrangeVault(cards, manualOrder: _manualOrder, hereRegion: _hereRegion);

  bool _isLocal(SimCard c) =>
      _hereRegion != null && c.countryCode.toUpperCase() == _hereRegion;

  /// Drops [dragged] onto [target]'s slot; the result becomes the manual
  /// order (over every live card, not just the filtered ones).
  Future<void> _reorder(String dragged, String target) async {
    final base = [
      for (final c in arrangeVault(_cards, manualOrder: _manualOrder).active)
        c.id
    ];
    final next = moveInOrder(base, dragged, target);
    if (identical(next, base)) return;
    Haptics.tick();
    setState(() => _manualOrder = next);
    final p = await SharedPreferences.getInstance();
    await p.setStringList(HomePage.manualOrderPrefsKey, next);
  }

  Future<void> _restoreAutoOrder() async {
    setState(() => _manualOrder = null);
    final p = await SharedPreferences.getInstance();
    await p.remove(HomePage.manualOrderPrefsKey);
    _toast('已恢复按到期日排序');
  }

  Future<void> _setHereRegion(String? code) async {
    setState(() => _hereRegion = code?.toUpperCase());
    final p = await SharedPreferences.getInstance();
    if (code == null) {
      await p.remove(HomePage.hereRegionPrefsKey);
    } else {
      await p.setString(HomePage.hereRegionPrefsKey, code.toUpperCase());
    }
  }

  Future<void> _writes = Future.value();

  /// Applies [change] to the latest cards, writes the result and only then
  /// shows it. Writes run one at a time so overlapping actions never save
  /// stale snapshots. False when the write failed (UI and vault unchanged).
  Future<bool> _persist(List<SimCard> Function(List<SimCard>) change) =>
      _persistBoth((cards, archive) => (change(cards), archive));

  /// Vault + archive variant of [_persist]. The list gaining the card is
  /// written first ([vaultFirst] when it moves into the vault), so an
  /// interrupted move leaves the card in both lists (load keeps the vault
  /// copy) rather than in neither.
  Future<bool> _persistBoth(
      (List<SimCard>, List<SimCard>) Function(List<SimCard>, List<SimCard>)
          change,
      {bool vaultFirst = false}) {
    final result = _writes.then((_) async {
      final (cards, archive) = change(_cards, _archive);
      var archiveWritten = false;
      try {
        if (vaultFirst && !identical(cards, _cards)) await _repo.save(cards);
        if (!identical(archive, _archive)) {
          await _repo.saveArchive(archive);
          archiveWritten = true;
        }
        if (!vaultFirst && !identical(cards, _cards)) await _repo.save(cards);
      } on Object catch (e) {
        // Roll the archive back so a failed vault write leaves storage as
        // it was (best effort; the original error is what gets reported).
        if (archiveWritten) {
          try {
            await _repo.saveArchive(_archive);
          } on Object catch (_) {}
        }
        if (mounted) _toast('保存失败，本地数据未改动: $e');
        return false;
      }
      if (mounted) {
        setState(() {
          _cards = cards;
          _archive = archive;
        });
      }
      _widgetBridge.sync(cards);
      return true;
    });
    _writes = result;
    return result;
  }

  void _toast(String msg,
          {VoidCallback? undo, String undoKey = 'undo-checkin'}) =>
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(
          content: Text(msg),
          behavior: SnackBarBehavior.floating,
          duration: undo == null
              ? const Duration(milliseconds: 4000)
              : const Duration(seconds: 5),
          persist: false,
          action: undo == null
              ? null
              : SnackBarAction(key: Key(undoKey), label: '撤销', onPressed: undo),
        ));

  void _selectCountry(String? code) {
    setState(() => _country = code);
    if (code == null) return;
    final pos = focusFor(code, _countries ?? const []);
    if (pos != null) _globe.flyTo(pos.$1, pos.$2);
  }

  void _onGlobeCountry(String? iso2, String name, double lon, double lat) {
    final known = iso2 != null && _cards.any((c) => c.countryCode == iso2);
    if (known) {
      _selectCountry(iso2);
    } else {
      _globe.flyTo(lon, lat);
      _toast('${iso2 ?? ''} $name · 暂无卡片'.trim());
    }
  }

  Future<void> _checkIn(SimCard card) async {
    SimCard? before, after;
    if (!await _persist((cards) => [
          for (final c in cards)
            if (c.id == card.id) after = (before = c).checkIn() else c
        ])) {
      return;
    }
    if (before == null || after == null) return;
    final (from, to) = (before!, after!);
    _toast(
        '${card.carrierName} 保号打卡成功，死线顺延至 '
        '${DateFormat('yyyy-MM-dd').format(to.nextDeadlineDate)}'
        '（${to.renewalBasis.label}）',
        undo: () => _undoCheckIn(from, to));
  }

  /// Puts back the card as it was before [after]'s check-in, unless it has
  /// changed since.
  Future<void> _undoCheckIn(SimCard before, SimCard after) async {
    if (!_cards.any((c) => identical(c, after))) {
      if (mounted) _toast('卡片已变更，无法撤销');
      return;
    }
    // On failure _persist has already shown the save error.
    if (await _persist((cards) =>
            [for (final c in cards) identical(c, after) ? before : c]) &&
        mounted) {
      _toast('已撤销打卡');
    }
  }

  Future<void> _openForm({SimCard? initial, int? presetSlot}) async {
    final result = await Navigator.of(context).push<SimCard>(MaterialPageRoute(
      builder: (_) => SimFormPage(
          initial: initial,
          presetSlot: presetSlot,
          existing: _cards,
          media: _media,
          presetMediumId: presetSlot == null ? null : _selectedMedium.id),
    ));
    if (result == null) return;
    final exists = _cards.any((c) => c.id == result.id);
    final today = dateOnly(DateTime.now());
    if (!await _persist((cards) {
      final old = cards.where((c) => c.id == result.id).firstOrNull;
      if (old == null) {
        return [
          ...cards,
          result.withEvent(CardEvent(
              at: today,
              type: CardEventType.create,
              deadline: result.nextDeadlineDate))
        ];
      }
      final changed = describeEdit(old, result);
      final edited = changed.isEmpty
          ? result
          : result.withEvent(CardEvent(
              at: today,
              type: CardEventType.edit,
              deadline: result.nextDeadlineDate,
              note: '修改 ${changed.join('、')}'));
      return [for (final c in cards) c.id == result.id ? edited : c];
    })) {
      return;
    }
    _toast(exists ? '已保存 ${result.carrierName}' : '已新增 ${result.carrierName}');
  }

  /// Moves [card] to the archive: hidden from globe, radar, matrix and stats,
  /// its passport kept. Permanent deletion lives in the archive.
  Future<void> _delete(SimCard card) async {
    final today = dateOnly(DateTime.now());
    SimCard? before, archived;
    var index = 0;
    if (!await _persistBoth((cards, archive) {
      index = cards.indexWhere((c) => c.id == card.id);
      if (index < 0) return (cards, archive);
      before = cards[index];
      archived = before!
          .copyWith(archivedAt: () => today)
          .withEvent(CardEvent(at: today, type: CardEventType.archive));
      return (
        cards.where((c) => c.id != card.id).toList(),
        [archived!, ...archive]
      );
    })) {
      return;
    }
    if (before == null) return;
    final (original, moved) = (before!, archived!);
    if (_slot != null && !_layout.slots.containsKey(_slot)) {
      setState(() => _slot = null);
    }
    Haptics.tick();
    _toast('已归档 ${card.carrierName}，可在归档区恢复',
        undoKey: 'undo-archive',
        undo: () => _persistBoth((cards, archive) {
              if (!archive.any((c) => identical(c, moved))) {
                return (cards, archive);
              }
              return (
                [...cards]..insert(index.clamp(0, cards.length), original),
                archive.where((c) => !identical(c, moved)).toList()
              );
            }, vaultFirst: true));
  }

  Future<void> _restore(SimCard card) async {
    final today = dateOnly(DateTime.now());
    var slotCleared = false, restoredNow = false;
    if (!await _persistBoth((cards, archive) {
      // A second tap while the first restore is still saving: nothing to do.
      if (!archive.any((c) => c.id == card.id) ||
          cards.any((c) => c.id == card.id)) {
        return (cards, archive);
      }
      restoredNow = true;
      var restored = card
          .copyWith(archivedAt: () => null)
          .withEvent(CardEvent(at: today, type: CardEventType.restore));
      final n = card.estkSlotNumber;
      final mid = card.resolvedMediumId;
      if (mid != null &&
          n != null &&
          cards
              .any((c) => c.resolvedMediumId == mid && c.estkSlotNumber == n)) {
        slotCleared = true;
        restored = restored.copyWith(estkSlotNumber: () => null);
      }
      return (
        [...cards, restored],
        archive.where((c) => c.id != card.id).toList()
      );
    }, vaultFirst: true)) {
      return;
    }
    if (!restoredNow) return;
    _toast(slotCleared
        ? '已恢复 ${card.carrierName}；原 ${_mediumName(card)} 槽位 #${card.estkSlotNumber} 已被占用，请重新分配'
        : '已恢复 ${card.carrierName}');
  }

  Future<void> _purge(SimCard card) async {
    var index = -1;
    SimCard? gone;
    if (!await _persistBoth((cards, archive) {
      index = archive.indexWhere((c) => c.id == card.id);
      if (index < 0) return (cards, archive);
      gone = archive[index];
      return (cards, archive.where((c) => c.id != card.id).toList());
    })) {
      return;
    }
    if (gone == null) return;
    final removed = gone!;
    Haptics.tick();
    _toast('已彻底删除 ${card.carrierName}',
        undoKey: 'undo-purge',
        undo: () => _persistBoth((cards, archive) {
              if (archive.any((c) => c.id == removed.id) ||
                  cards.any((c) => c.id == removed.id)) {
                return (cards, archive);
              }
              return (
                cards,
                [...archive]..insert(index.clamp(0, archive.length), removed)
              );
            }));
  }

  Future<void> _exportIcs(List<SimCard> cards, String name) async {
    final ics = buildIcsCalendar(cards, maskNumbers: _maskNumbers);
    final path = await saveTextFile(name, ics);
    if (path != null) {
      _toast('已导出日历: $path');
    } else {
      await Clipboard.setData(ClipboardData(text: ics));
      _toast('当前平台无文件系统，ICS 文本已复制到剪贴板');
    }
  }

  @override
  Widget build(BuildContext context) {
    final filtered = _filtered;
    if (_loading) {
      return const Scaffold(body: SafeArea(child: _Skeleton()));
    }
    final page = Hud.isCompact(context)
        ? _mobileScaffold(filtered)
        : _desktopScaffold(filtered);
    // One backdrop snapshot shared by every floating glass layer.
    return MediumScope(media: _media, child: BackdropGroup(child: page));
  }

  /// The floating glass top bar plus a scroll view that starts below it but
  /// paints (unclipped) underneath it, so content visibly slides under the
  /// frosted bar while hit testing and ensureVisible stay below the bar.
  Widget _underTopBar(
      Widget topBarChild, Widget scrollable, ScrollController controller) {
    final inset = MediaQuery.viewPaddingOf(context).top;
    return Stack(children: [
      Positioned.fill(
          top: _topBarHeight, child: RepaintBoundary(child: scrollable)),
      Positioned(
        top: 0,
        left: 0,
        right: 0,
        child: SizeReporter(
          onSize: (s) {
            if ((s.height - _topBarHeight).abs() > .5) {
              setState(() => _topBarHeight = s.height);
            }
          },
          // Dragging the bar scrolls the page, as dragging the content does.
          child: GestureDetector(
            onVerticalDragUpdate: (d) {
              if (!controller.hasClients) return;
              final p = controller.position;
              p.jumpTo((p.pixels - d.delta.dy)
                  .clamp(p.minScrollExtent, p.maxScrollExtent));
            },
            onVerticalDragEnd: (d) {
              if (!controller.hasClients) return;
              final p = controller.position;
              if (p is ScrollPositionWithSingleContext) {
                p.goBallistic(-(d.primaryVelocity ?? 0));
              }
            },
            child: GlassPanel(
              key: const Key('top-bar'),
              floating: true,
              borderRadius:
                  const BorderRadius.vertical(bottom: Radius.circular(20)),
              padding: EdgeInsets.fromLTRB(
                  Hud.isCompact(context) ? 12 : 24,
                  inset + (Hud.isCompact(context) ? 6 : 10),
                  Hud.isCompact(context) ? 8 : 24,
                  Hud.isCompact(context) ? 6 : 10),
              child: topBarChild,
            ),
          ),
        ),
      ),
    ]);
  }

  Widget _desktopScaffold(List<SimCard> filtered) => Scaffold(
        body: SafeArea(
          top: false,
          child: _underTopBar(
            _header(),
            ListView(
              controller: _desktopScroll,
              clipBehavior: Clip.none,
              padding: const EdgeInsets.fromLTRB(24, 16, 24, 40),
              children: [
                _hero(),
                const SizedBox(height: 18),
                _hud(filtered),
                const SizedBox(height: 18),
                _bento(),
                const SizedBox(height: 18),
                _searchBar(filtered.length),
                const SizedBox(height: 16),
                _gallery(filtered),
                _archiveSection(),
              ],
            ),
            _desktopScroll,
          ),
        ),
      );

  Widget _hud(List<SimCard> filtered) => RepaintBoundary(
          child: HudStage(
        allCards: _cards,
        filteredCards: filtered,
        countries: _countries,
        atlasError: _atlasError,
        controller: _globe,
        mediaFilter: _mediaFilter,
        onMediaFilter: (m) => setState(() => _mediaFilter = m),
        selectedCountry: _country,
        onSelectCountry: _selectCountry,
        onGlobeCountryTap: _onGlobeCountry,
        onCheckIn: _checkIn,
        onAddCard: () => _openForm(),
      ));

  void _openBackup() => Navigator.of(context).push(MaterialPageRoute(
        builder: (_) => BackupPage(
          cards: [..._cards, ..._archive],
          media: _media,
          onImport: (all, media) async {
            // A pre-v3.4 backup has no medium list: keep the current one.
            final nextMedia = reconcileMedia(media ?? _media, all);
            final previousMedia = _media;
            // Media first: a failure aborts the import before any card is
            // replaced, so cards never land on stale medium definitions.
            try {
              await _repo.saveMedia(nextMedia);
            } on Object catch (e) {
              _toast('载体列表保存失败，未导入: $e');
              return false;
            }
            if (!await _persistBoth((_, __) => (
                  all.where((c) => c.archivedAt == null).toList(),
                  all.where((c) => c.archivedAt != null).toList(),
                ))) {
              try {
                await _repo.saveMedia(previousMedia);
              } on Object catch (_) {}
              return false;
            }
            setState(() {
              _country = null;
              _slot = null;
              _media = nextMedia;
              if (!nextMedia.any((m) => m.id == _mediumSel)) {
                _mediumSel = nextMedia.first.id;
              }
            });
            return true;
          },
        ),
      ));

  // ---------------------------------------------------------------------------
  // Phone portrait presentation: a dedicated layout, not the desktop page
  // scaled down. One scrolling column split into three sections (Atlas /
  // Bento / Cards) with a floating glass dock that jumps between them and
  // hosts the primary "new SIM" action within thumb reach.
  // ---------------------------------------------------------------------------

  static const _sections = [
    (Icons.public, '地球'),
    (Icons.grid_view_rounded, '概览'),
    (Icons.style_outlined, '卡库'),
  ];

  Widget _mobileScaffold(List<SimCard> filtered) {
    final mq = MediaQuery.of(context);
    final keyboardOpen = mq.viewInsets.bottom > 0;
    final dockSpace = 64 + 12 + mq.viewPadding.bottom;
    Widget section(int i, Widget child) =>
        KeyedSubtree(key: _sectionKeys[i], child: child);
    return Scaffold(
      body: Stack(children: [
        _underTopBar(
          _mobileHeader(),
          NotificationListener<ScrollUpdateNotification>(
            onNotification: (_) {
              _syncSection();
              return false;
            },
            child: SingleChildScrollView(
              key: const Key('mobile-scroll'),
              controller: _mobileScroll,
              clipBehavior: Clip.none,
              padding: EdgeInsets.fromLTRB(
                  12, 8, 12, keyboardOpen ? 16 : dockSpace + 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  section(
                      0,
                      Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            _hero(),
                            const SizedBox(height: 10),
                            _hud(filtered),
                          ])),
                  const SizedBox(height: 22),
                  section(
                      1,
                      Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            _sectionTitle('Bento · 概览', '${_cards.length} 张卡'),
                            _bento(),
                          ])),
                  const SizedBox(height: 22),
                  section(
                      2,
                      Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            _sectionTitle('Card Vault · 卡库',
                                '${filtered.length} / ${_cards.length}',
                                trailing: IconButton(
                                  key: const Key('vault-mode'),
                                  tooltip: _stackMode ? '列表视图' : '卡叠视图',
                                  onPressed: () {
                                    Haptics.tick();
                                    setState(() => _stackMode = !_stackMode);
                                  },
                                  icon: Icon(
                                      _stackMode
                                          ? Icons.view_agenda_outlined
                                          : Icons.layers_outlined,
                                      color: context.hud.muted),
                                )),
                            _searchBar(filtered.length),
                            const SizedBox(height: 14),
                            _vaultPager(filtered),
                            _archiveSection(),
                          ])),
                ],
              ),
            ),
          ),
          _mobileScroll,
        ),
        if (!keyboardOpen)
          Positioned(
            left: 12,
            right: 12,
            bottom: 12 + mq.viewPadding.bottom,
            child: _dock(),
          ),
      ]),
    );
  }

  void _syncSection() {
    var current = 0;
    for (var i = 0; i < _sectionKeys.length; i++) {
      final box = _sectionKeys[i].currentContext?.findRenderObject();
      if (box is RenderBox &&
          box.attached &&
          box.localToGlobal(Offset.zero).dy <= 200) {
        current = i;
      }
    }
    if (current != _section) setState(() => _section = current);
  }

  void _jumpTo(int i) {
    final ctx = _sectionKeys[i].currentContext;
    final duration = Motion.of(context, Motion.long);
    setState(() => _section = i);
    if (i == 0) {
      if (duration == Duration.zero) {
        _mobileScroll.jumpTo(0);
      } else {
        _mobileScroll.animateTo(0,
            duration: duration, curve: Motion.effectsSlowCurve);
      }
    } else if (ctx != null) {
      Scrollable.ensureVisible(ctx,
          duration: duration, curve: Motion.effectsSlowCurve);
    }
  }

  Widget _sectionTitle(String title, String meta, {Widget? trailing}) =>
      Padding(
        padding: const EdgeInsets.fromLTRB(4, 0, 4, 10),
        child: Row(children: [
          Container(
              width: 3,
              height: 14,
              decoration: BoxDecoration(
                  color: context.hud.sky,
                  borderRadius: BorderRadius.circular(2))),
          const SizedBox(width: 8),
          Expanded(child: HudLabel(title, color: context.hud.fg)),
          Text(meta,
              style: Hud.mono.copyWith(fontSize: 11, color: context.hud.dim)),
          if (trailing != null) trailing,
        ]),
      );

  Widget _mobileHeader() => Row(children: [
        Container(
          width: 36,
          height: 36,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(11),
            border: Border.all(color: context.hud.sky.withValues(alpha: .5)),
            color: context.hud.sky.withValues(alpha: .12),
          ),
          child: Icon(Icons.public, color: context.hud.sky, size: 20),
        ),
        const SizedBox(width: 10),
        Expanded(
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              const Flexible(
                child: Text('SIMVault',
                    overflow: TextOverflow.ellipsis,
                    style:
                        TextStyle(fontSize: 18, fontWeight: FontWeight.w900)),
              ),
              const SizedBox(width: 6),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(5),
                    border: Border.all(
                        color: context.hud.sky.withValues(alpha: .5))),
                child: Text('v3.5',
                    style: Hud.mono
                        .copyWith(fontSize: 9.5, color: context.hud.sky)),
              ),
            ]),
            Text('WORLD CARD ATLAS · LOCAL-FIRST',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Hud.mono.copyWith(
                    fontSize: 9.5, letterSpacing: 1, color: context.hud.dim)),
          ]),
        ),
        IconButton(
          key: const Key('theme-menu'),
          tooltip: '主题：浅色 / 深色 / 跟随系统',
          onPressed: () => showThemeModeSheet(context),
          icon: Icon(
              themeModeOptions
                  .firstWhere((o) => o.$1 == ThemeModeScope.of(context).value)
                  .$2,
              color: context.hud.muted),
        ),
        IconButton(
          key: const Key('open-settings'),
          tooltip: '设置',
          onPressed: _openSettings,
          icon: Icon(Icons.tune, color: context.hud.muted),
        ),
        IconButton(
          key: const Key('export-all-ics'),
          tooltip: '导出全部 ICS',
          onPressed: () => _exportIcs(_cards, 'SIMVault_all_deadlines.ics'),
          icon: Icon(Icons.event_outlined, color: context.hud.muted),
        ),
        IconButton(
          key: const Key('open-backup'),
          tooltip: 'JSON 备份',
          onPressed: _openBackup,
          icon: Icon(Icons.data_object, color: context.hud.muted),
        ),
      ]);

  Widget _dock() => GlassPanel(
        key: const Key('mobile-dock'),
        radius: 22,
        padding: const EdgeInsets.all(6),
        floating: true,
        child: SizedBox(
          height: 52,
          child: Row(children: [
            for (var i = 0; i < _sections.length; i++)
              Expanded(
                child: InkWell(
                  key: Key('dock-$i'),
                  borderRadius: BorderRadius.circular(16),
                  onTap: () {
                    Haptics.tick();
                    _jumpTo(i);
                  },
                  child: AnimatedContainer(
                    duration: Motion.of(context, Motion.short),
                    curve: Motion.effectsFastCurve,
                    margin: const EdgeInsets.symmetric(horizontal: 2),
                    decoration: BoxDecoration(
                      color: _section == i
                          ? context.hud.sky.withValues(alpha: .14)
                          : Colors.transparent,
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(
                          color: _section == i
                              ? context.hud.sky.withValues(alpha: .35)
                              : Colors.transparent),
                    ),
                    child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(_sections[i].$1,
                              size: 20,
                              color: _section == i
                                  ? context.hud.sky
                                  : context.hud.muted),
                          const SizedBox(height: 2),
                          Text(_sections[i].$2,
                              style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w600,
                                  color: _section == i
                                      ? context.hud.sky
                                      : context.hud.muted)),
                        ]),
                  ),
                ),
              ),
            const SizedBox(width: 6),
            SizedBox(
              height: 52,
              child: FilledButton.icon(
                key: const Key('add-card'),
                style: FilledButton.styleFrom(
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(16))),
                onPressed: () => _openForm(),
                icon: const Icon(Icons.add, size: 18),
                label: const Text('新增'),
              ),
            ),
          ]),
        ),
      );

  Widget _header() => Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        runSpacing: 10,
        children: [
          Row(mainAxisSize: MainAxisSize.min, children: [
            Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(12),
                border:
                    Border.all(color: context.hud.sky.withValues(alpha: .5)),
                color: context.hud.sky.withValues(alpha: .12),
              ),
              child: Icon(Icons.public, color: context.hud.sky),
            ),
            const SizedBox(width: 12),
            Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                const Text('SIMVault',
                    style:
                        TextStyle(fontSize: 20, fontWeight: FontWeight.w900)),
                const SizedBox(width: 8),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(
                          color: context.hud.sky.withValues(alpha: .5))),
                  child: Text('v3.5 WORLD CARD ATLAS',
                      style: Hud.mono
                          .copyWith(fontSize: 10, color: context.hud.sky)),
                ),
              ]),
              Text('GLOBAL SIM ATLAS · KEEP-ALIVE RADAR · LOCAL-FIRST',
                  style:
                      Hud.mono.copyWith(fontSize: 10, color: context.hud.dim)),
            ]),
          ]),
          Wrap(
              spacing: 8,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                const ThemeModeSwitch(),
                IconButton(
                  key: const Key('open-settings'),
                  tooltip: '设置',
                  onPressed: _openSettings,
                  icon: Icon(Icons.tune, color: context.hud.muted),
                ),
                OutlinedButton.icon(
                  key: const Key('export-all-ics'),
                  onPressed: () =>
                      _exportIcs(_cards, 'SIMVault_all_deadlines.ics'),
                  icon: const Icon(Icons.event, size: 16),
                  label: const Text('导出全部 ICS'),
                ),
                OutlinedButton.icon(
                  key: const Key('open-backup'),
                  onPressed: _openBackup,
                  icon: const Icon(Icons.data_object, size: 16),
                  label: const Text('JSON 备份'),
                ),
                FilledButton.icon(
                  key: const Key('add-card'),
                  onPressed: () => _openForm(),
                  icon: const Icon(Icons.add, size: 16),
                  label: const Text('新增 SIM'),
                ),
              ]),
        ],
      );

  Widget _bento() {
    final layout = _layout;
    final sorted = _cards.where((c) => c.hasDeadline).toList()
      ..sort((a, b) => a.effectiveDeadline.compareTo(b.effectiveDeadline));
    final urgent = sorted.isEmpty ? null : sorted.first;
    final monthly = _cards.fold<double>(0, (s, c) => s + c.monthlyCny);
    final annual = annualCostByCurrency(_cards);
    final annualCny = _cards.fold<double>(0, (s, c) => s + c.annualCny);
    int count(MediaType m) => _cards.where((c) => c.mediaType == m).length;
    int tier(UrgencyTier t) => sorted.where((c) => c.urgency() == t).length;
    final regions = {for (final c in _cards) c.countryCode}.length;
    final active = _cards.where((c) => c.isActive).length;

    final tiles = <Widget>[
      _BentoTile(children: [
        const HudLabel('01 / Global Vault'),
        const SizedBox(height: 10),
        Text('${_cards.length}', style: Hud.tileMetric.copyWith(fontSize: 26)),
        Text('$regions 个国家/地区 · $active 张在线 / ${_cards.length - active} 张待机',
            style: TextStyle(fontSize: 11, color: context.hud.muted)),
        const SizedBox(height: 12),
        ClipRRect(
          borderRadius: BorderRadius.circular(4),
          child: Row(children: [
            for (final m in MediaType.values)
              if (count(m) > 0)
                Expanded(
                    flex: count(m),
                    child:
                        Container(height: 6, color: context.hud.mediaColor(m))),
            if (_cards.isEmpty)
              Expanded(child: Container(height: 6, color: context.hud.line)),
          ]),
        ),
        const SizedBox(height: 8),
        Wrap(spacing: 10, children: [
          for (final m in MediaType.values)
            Text('● ${m.label} ${count(m)}',
                style: TextStyle(
                    fontSize: 10.5, color: context.hud.mediaColor(m))),
        ]),
      ]),
      _BentoTile(children: [
        HudLabel('02 / Deadline Shield', color: context.hud.rose),
        const SizedBox(height: 10),
        if (urgent == null)
          HudEmptyState(
            key: const Key('shield-empty'),
            compact: true,
            title: '暂无待保号卡片',
            message: '新增带保号周期的卡即可自动开启倒计时守护。',
            primaryLabel: '新增 SIM',
            primaryKey: const Key('shield-empty-add'),
            onPrimary: () => _openForm(),
          )
        else ...[
          Row(children: [
            CountdownRing(card: urgent, size: 40),
            const SizedBox(width: 10),
            Expanded(
              child: Text(urgent.carrierName,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                      fontSize: 15, fontWeight: FontWeight.w800)),
            ),
            Text('${urgent.daysRemaining()}d',
                style: Hud.cardDays.copyWith(
                    fontSize: 24,
                    fontWeight: FontWeight.w900,
                    color: context.hud.tierColor(urgent.urgency()))),
          ]),
          Text(urgent.keepAliveAction,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 11, color: context.hud.muted)),
          const SizedBox(height: 10),
          Row(children: [
            Expanded(
              child: Text(
                  'P1 ${tier(UrgencyTier.p1)} · P2 ${tier(UrgencyTier.p2)} · OK ${tier(UrgencyTier.ok)}',
                  overflow: TextOverflow.ellipsis,
                  style: Hud.mono
                      .copyWith(fontSize: 11, color: context.hud.muted)),
            ),
            TextButton(
              key: const Key('bento-checkin'),
              onPressed: () => _checkIn(urgent),
              child: const Text('立即打卡'),
            ),
          ]),
        ],
      ]),
      _BentoTile(children: [
        HudLabel(
            Hud.isCompact(context)
                ? '03 / Cost · CNY'
                : '03 / Cost Engine (CNY)',
            color: context.hud.emerald),
        const SizedBox(height: 10),
        Text('¥${monthly.toStringAsFixed(2)}',
            style: Hud.tileMetric.copyWith(fontSize: 24)),
        Text('/ 月 · 年化 ¥${(monthly * 12).toStringAsFixed(2)}',
            style: TextStyle(fontSize: 11, color: context.hud.muted)),
        const SizedBox(height: 12),
        Text(
            exchangeRatesToCny.entries
                .where((e) =>
                    e.key != 'CNY' && _cards.any((c) => c.currency == e.key))
                .map((e) => '${e.key} ${e.value}')
                .join('  '),
            style: Hud.mono.copyWith(fontSize: 10.5, color: context.hud.dim)),
        const SizedBox(height: 8),
        Text('年保号成本 ≈ ¥${annualCny.toStringAsFixed(0)}',
            style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w700,
                color: context.hud.emerald)),
        Text(
            annual.isEmpty
                ? '—'
                : annual.entries
                    .map((e) => '${e.key} ${_money(e.value)}')
                    .join(' · '),
            key: const Key('annual-cost'),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: Hud.mono.copyWith(fontSize: 10.5, color: context.hud.muted)),
      ]),
      _BentoTile(
        key: const Key('estk-bento'),
        children: [
          EstkMatrixCard(
            compact: Hud.isCompact(context),
            layout: layout,
            selectedSlot: _slot,
            onSelectSlot: (n) => setState(() => _slot = n),
            onWriteToSlot: (n) => _openForm(presetSlot: n),
            onRenameSlot: _renameSlot,
            media: _media,
            onSelectMedium: (id) => setState(() {
              _mediumSel = id;
              _slot = null;
            }),
            onManageMedia: _manageMedia,
          ),
        ],
      ),
    ];

    if (Hud.isCompact(context)) {
      // Phone bento: two small stat tiles side by side, the deadline and the
      // 15-slot matrix full width, every tile sized by its own content.
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        IntrinsicHeight(
          child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Expanded(child: tiles[0]),
            const SizedBox(width: 10),
            Expanded(child: tiles[2]),
          ]),
        ),
        const SizedBox(height: 10),
        tiles[1],
        const SizedBox(height: 10),
        _riverTile(),
        const SizedBox(height: 10),
        tiles[3],
      ]);
    }
    return LayoutBuilder(builder: (context, c) {
      final cols = c.maxWidth >= 1200 ? 4 : (c.maxWidth >= 640 ? 2 : 1);
      final w = (c.maxWidth - 14 * (cols - 1)) / cols;
      return Wrap(
        spacing: 14,
        runSpacing: 14,
        children: [
          for (final t in tiles) SizedBox(width: w, height: 232, child: t),
          SizedBox(width: c.maxWidth, child: _riverTile()),
        ],
      );
    });
  }

  Widget _searchBar(int shown) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [_searchField(shown), _typeBar(), _tagBar()]);

  List<String> get _allTags =>
      normalizeTags([for (final c in _cards) ...c.tags]);

  /// Plan type (预付/上台) and card kind filters; only kinds in use are shown.
  Widget _typeBar() {
    final kinds = {for (final c in _cards) c.kind};
    final hasPostpaid = _cards.any((c) => c.planType == PlanType.postpaid);
    if (!hasPostpaid && kinds.length < 2) return const SizedBox.shrink();
    Widget chip(Key key, String label, bool selected, VoidCallback onTap) =>
        MorphFilterChip(
          key: key,
          label: label,
          selected: selected,
          onTap: () {
            Haptics.tick();
            setState(onTap);
          },
        );
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Wrap(spacing: 6, runSpacing: 6, children: [
        for (final t in PlanType.values)
          chip(Key('plan-filter-${t.name}'), t.label, _planFilter == t,
              () => _planFilter = _planFilter == t ? null : t),
        for (final k in CardKind.values)
          if (kinds.contains(k))
            chip(Key('kind-filter-${k.name}'), k.label, _kindFilter == k,
                () => _kindFilter = _kindFilter == k ? null : k),
      ]),
    );
  }

  /// Tag filter pills shared by the card vault and the time river.
  Widget _tagBar({String keyPrefix = 'tag'}) {
    final tags = _allTags;
    if (tags.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Wrap(spacing: 6, runSpacing: 6, children: [
        for (final t in [null, ...tags])
          MorphFilterChip(
            key: Key('$keyPrefix-${t ?? 'all'}'),
            label: t == null ? '全部标签' : '#$t',
            selected: _tag == t,
            onTap: () {
              Haptics.tick();
              setState(() => _tag = t);
            },
          ),
      ]),
    );
  }

  Widget _searchField(int shown) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
        decoration: BoxDecoration(
          color: context.hud.panel,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: context.hud.line),
        ),
        child: Row(children: [
          Icon(Icons.search, size: 18, color: context.hud.dim),
          const SizedBox(width: 8),
          Expanded(
            child: TextField(
              controller: _search,
              onChanged: (_) => setState(() {}),
              decoration: const InputDecoration(
                hintText: '搜索运营商 / 号码 / 宿主 / 绑定服务…',
                border: InputBorder.none,
                isDense: true,
              ),
            ),
          ),
          Text('$shown / ${_cards.length}',
              style: Hud.mono.copyWith(fontSize: 11, color: context.hud.muted)),
          if (_mediaFilter != null ||
              _country != null ||
              _slot != null ||
              _tag != null ||
              _planFilter != null ||
              _kindFilter != null ||
              _search.text.isNotEmpty)
            TextButton(
              onPressed: () => setState(() {
                _mediaFilter = null;
                _country = null;
                _slot = null;
                _tag = null;
                _planFilter = null;
                _kindFilter = null;
                _search.clear();
              }),
              child: const Text('重置筛选'),
            ),
        ]),
      );

  Widget _archiveSection() {
    if (_archive.isEmpty) return const SizedBox.shrink();
    final h = context.hud;
    Widget row(SimCard c) => Padding(
          key: Key('archived-${c.id}'),
          padding: const EdgeInsets.only(bottom: 8),
          child: GlassPanel(
            solid: true,
            radius: 14,
            padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
            child: Row(children: [
              Expanded(
                child: ColorFiltered(
                  colorFilter: _greyscale,
                  child: Opacity(
                    opacity: .7,
                    child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('${c.countryCode}  ${c.carrierName}',
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                  fontSize: 13, fontWeight: FontWeight.w700)),
                          Text(
                              '${c.phoneNumber.isEmpty ? '未录入号码' : c.phoneNumber} · '
                              '归档于 ${c.archivedAt == null ? '—' : DateFormat('yyyy-MM-dd').format(c.archivedAt!)} · '
                              '护照 ${c.events.length} 条',
                              overflow: TextOverflow.ellipsis,
                              style: Hud.mono
                                  .copyWith(fontSize: 10.5, color: h.muted)),
                        ]),
                  ),
                ),
              ),
              TextButton(
                  key: Key('restore-${c.id}'),
                  onPressed: () => _restore(c),
                  child: const Text('恢复')),
              TextButton(
                  key: Key('purge-${c.id}'),
                  style: TextButton.styleFrom(foregroundColor: h.rose),
                  onPressed: () => _purge(c),
                  child: const Text('彻底删除')),
            ]),
          ),
        );
    return Padding(
      padding: const EdgeInsets.only(top: 22),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        InkWell(
          key: const Key('archive-toggle'),
          borderRadius: BorderRadius.circular(10),
          onTap: () => setState(() => _archiveOpen = !_archiveOpen),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: Hud.minTap),
            child: Row(children: [
              Icon(Icons.inventory_2_outlined, size: 18, color: h.dim),
              const SizedBox(width: 8),
              Expanded(
                  child: HudLabel('Archive · 归档区 ${_archive.length}',
                      color: h.muted)),
              Icon(_archiveOpen ? Icons.expand_less : Icons.expand_more,
                  color: h.dim),
            ]),
          ),
        ),
        if (_archiveOpen) ...[
          const SizedBox(height: 8),
          for (final c in _archive) row(c),
        ],
      ]),
    );
  }

  /// 120-day time river: deadlines and reminder points on one axis; tap a
  /// point to jump to its card.
  Widget _riverTile() {
    final h = context.hud;
    final cards = _tag == null
        ? _cards
        : _cards.where((c) => c.tags.contains(_tag)).toList();
    final events = buildTimeRiver(cards);
    final fmt = DateFormat('MM-dd');
    Color colorOf(RiverEvent e) => e.kind == RiverKind.deadline
        ? h.tierColor(e.card.urgency())
        : brandColor(e.card, h);
    return _BentoTile(key: const Key('time-river'), children: [
      Row(children: [
        Expanded(
            child: HudLabel('05 / Time River · $riverDays 天', color: h.sky)),
        Text('${events.length} 个节点',
            style: Hud.mono.copyWith(fontSize: 11, color: h.muted)),
      ]),
      _tagBar(keyPrefix: 'river-tag'),
      const SizedBox(height: 10),
      SizedBox(
        height: 34,
        child: LayoutBuilder(builder: (context, box) {
          final w = box.maxWidth;
          return Stack(clipBehavior: Clip.none, children: [
            Positioned(
                left: 0,
                right: 0,
                top: 16,
                child: Container(height: 2, color: h.line)),
            for (final d in [0, 30, 60, 90, 120])
              Positioned(
                left: d == riverDays ? null : (w - 1) * d / riverDays,
                right: d == riverDays ? 0 : null,
                top: 20,
                child: Text(d == 0 ? '今天' : '+$d',
                    style: Hud.mono.copyWith(fontSize: 9, color: h.dim)),
              ),
            for (final e in events)
              Positioned(
                left: (w - 10) * e.days / riverDays,
                top: e.kind == RiverKind.deadline ? 11 : 13,
                child: Container(
                  width: e.kind == RiverKind.deadline ? 12 : 8,
                  height: e.kind == RiverKind.deadline ? 12 : 8,
                  decoration: BoxDecoration(
                    shape: e.kind == RiverKind.deadline
                        ? BoxShape.rectangle
                        : BoxShape.circle,
                    color: colorOf(e),
                    border: Border.all(color: h.panel, width: 1.5),
                  ),
                ),
              ),
          ]);
        }),
      ),
      const SizedBox(height: 6),
      if (events.isEmpty)
        HudEmptyState(
          key: const Key('river-empty'),
          compact: true,
          title: '未来 $riverDays 天暂无到期事件',
          message: '所有已追踪卡片都在安全期内，可随时录入新卡。',
          primaryLabel: '新增 SIM',
          primaryKey: const Key('river-empty-add'),
          onPrimary: () => _openForm(),
        )
      else
        SizedBox(
          height: 56,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            itemCount: events.length,
            separatorBuilder: (_, __) => const SizedBox(width: 8),
            itemBuilder: (context, i) {
              final e = events[i];
              return Pressable(
                onTap: () => _focusCard(e.card),
                child: Container(
                  key: Key('river-${e.card.id}-${e.kind.name}-${e.offset}'),
                  constraints: const BoxConstraints(
                      minHeight: Hud.minTap, minWidth: 120),
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  decoration: BoxDecoration(
                    color: h.well,
                    borderRadius: BorderRadius.circular(10),
                    border:
                        Border(left: BorderSide(color: colorOf(e), width: 3)),
                  ),
                  child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                            '${fmt.format(e.date)} · ${e.days == 0 ? '今天' : '${e.days} 天后'}',
                            style: Hud.mono.copyWith(
                                fontSize: 10.5,
                                fontWeight: FontWeight.w700,
                                color: colorOf(e))),
                        Text('${e.card.carrierName} · ${e.label}',
                            style: TextStyle(fontSize: 11, color: h.fg)),
                      ]),
                ),
              );
            },
          ),
        ),
    ]);
  }

  /// Scrolls to [card] (clearing filters that hide it) and highlights it.
  Future<void> _focusCard(SimCard card) async {
    Haptics.tick();
    setState(() {
      if (!_filtered.any((c) => c.id == card.id)) {
        _mediaFilter = null;
        _country = null;
        _slot = null;
        _tag = null;
        _planFilter = null;
        _kindFilter = null;
        _search.clear();
      }
      _vaultPage = 0;
      _stackOpen = card.id;
      _focused = card.id;
    });
    final duration = Motion.of(context, Motion.medium);
    await WidgetsBinding.instance.endOfFrame;
    // The desktop page is a lazy list: step down until the card is built.
    for (var i = 0;
        i < 40 &&
            _cardKeys[card.id]?.currentContext == null &&
            _desktopScroll.hasClients &&
            _desktopScroll.position.pixels <
                _desktopScroll.position.maxScrollExtent;
        i++) {
      _desktopScroll.jumpTo(math.min(_desktopScroll.position.pixels + 400,
          _desktopScroll.position.maxScrollExtent));
      await WidgetsBinding.instance.endOfFrame;
    }
    final ctx = _cardKeys[card.id]?.currentContext;
    if (ctx != null && ctx.mounted) {
      await Scrollable.ensureVisible(ctx,
          alignment: .2, duration: duration, curve: Motion.effectsCurve);
    }
    await Future<void>.delayed(const Duration(seconds: 2));
    if (mounted && _focused == card.id) setState(() => _focused = null);
  }

  Future<void> _smsRenewal(SimCard card) async {
    final r = await Navigator.of(context).push<SmsRenewal>(
        MaterialPageRoute(builder: (_) => SmsRenewalPage(card: card)));
    if (r == null) return;
    SimCard? after;
    if (!await _persist((cards) => [
          for (final c in cards)
            if (c.id == card.id)
              after = c.recordTopUp(amount: r.amount, deadline: r.deadline)
            else
              c
        ])) {
      return;
    }
    if (after == null) return;
    Haptics.success();
    _toast('${card.carrierName} 已记录充值，死线 '
        '${DateFormat('yyyy-MM-dd').format(after!.nextDeadlineDate)}');
  }

  /// Long-press / right-click on a slot: name the profile living there.
  Future<void> _renameSlot(int n) async {
    final card = _layout.slots[n];
    if (card == null) {
      _toast('槽位 #$n 还没有 Profile，先写入再起昵称');
      return;
    }
    Haptics.tick();
    final name = await showDialog<String>(
      context: context,
      builder: (_) => _SlotNicknameDialog(slot: n, card: card),
    );
    if (name == null || name.trim() == card.profileName) return;
    if (await _persist((cards) => [
          for (final c in cards)
            c.id == card.id ? c.copyWith(profileName: name.trim()) : c
        ])) {
      _toast(
          name.trim().isEmpty ? '已清除槽位 #$n 昵称' : '槽位 #$n 命名为「${name.trim()}」');
    }
  }

  Future<void> _autoCheckUpdate() async {
    final r = await _updates.checker.autoCheck();
    if (r == null || !mounted) return;
    await showUpdateAvailable(context,
        release: r.release!, current: r.current, host: _updates.host);
  }

  Future<void> _checkUpdateNow() async {
    _toast('正在检查更新…');
    final r = await _updates.checker.check();
    if (!mounted) return;
    ScaffoldMessenger.of(context).hideCurrentSnackBar();
    if (r.status == UpdateStatus.available) {
      await showUpdateAvailable(context,
          release: r.release!, current: r.current, host: _updates.host);
    } else {
      await showUpdateResult(context, r, _updates.host);
    }
  }

  Future<void> _openSettings() => showGlassBottomSheet<void>(
        context,
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, setSheet) => SafeArea(
            child: SingleChildScrollView(
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                ListTile(
                  key: const Key('here-region'),
                  leading: const Icon(Icons.push_pin_outlined),
                  title: Text(_hereRegion == null
                      ? '我现在在：未设置'
                      : '我现在在：${regionName(_hereRegion!)}'),
                  subtitle: const Text('手动选择所在地区，该地区的卡置顶并标「当地」；不使用定位'),
                  trailing: _hereRegion == null
                      ? null
                      : IconButton(
                          key: const Key('here-clear'),
                          tooltip: '清除',
                          icon: const Icon(Icons.close),
                          onPressed: () async {
                            await _setHereRegion(null);
                            setSheet(() {});
                          }),
                  onTap: () async {
                    final r = await showRegionPicker(ctx);
                    if (r == null) return;
                    await _setHereRegion(r.code);
                    setSheet(() {});
                  },
                ),
                if (_manualOrder != null)
                  ListTile(
                    key: const Key('settings-restore-order'),
                    leading: const Icon(Icons.sort),
                    title: const Text('恢复按到期日排序'),
                    subtitle: const Text('清除长按拖动保存的手动顺序'),
                    onTap: () async {
                      await _restoreAutoOrder();
                      setSheet(() {});
                    },
                  ),
                SwitchListTile(
                  key: const Key('privacy-switch'),
                  title: const Text('提醒隐私：隐藏完整号码'),
                  subtitle: const Text('开启后，ICS 日历的标题、描述和提醒里只显示号码尾号 4 位'),
                  value: _maskNumbers,
                  onChanged: (v) async {
                    setState(() => _maskNumbers = v);
                    setSheet(() {});
                    final p = await SharedPreferences.getInstance();
                    await p.setBool(privacyPrefsKey, v);
                  },
                ),
                // The web build is served, not installed: nothing to update.
                if (!kIsWeb)
                  ListTile(
                    key: const Key('check-update'),
                    leading: const Icon(Icons.system_update_alt),
                    title: const Text('检查更新'),
                    subtitle: FutureBuilder<String>(
                      future: _version,
                      builder: (_, v) => Text(
                          '当前版本 ${v.data?.isNotEmpty == true ? 'v${v.data}' : '—'}'
                          ' · 启动时每天自动检查一次 GitHub Releases'),
                    ),
                    onTap: () {
                      Navigator.pop(ctx);
                      _checkUpdateNow();
                    },
                  ),
                const SizedBox(height: 12),
              ]),
            ),
          ),
        ),
      );

  Widget _flipCard(SimCard card) => KeyedSubtree(
      key: _cardKeys.putIfAbsent(card.id, GlobalKey.new),
      child: FlipSimCard(
        key: ValueKey('flip-card-${card.id}'),
        card: card,
        highlighted: _slot != null || _focused == card.id,
        local: _isLocal(card),
        onSmsRenewal: () => _smsRenewal(card),
        onCheckIn: () => _checkIn(card),
        onEdit: () => _openForm(initial: card),
        onDelete: () => _delete(card),
        onExportIcs: () => _exportIcs([
          card
        ], 'SIMVault_${card.carrierName}_${card.nextDeadlineDate.toIso8601String().substring(0, 10)}.ics'),
      ));

  Widget _gallery(List<SimCard> cards) {
    if (_cards.isEmpty) return _emptyVault();
    if (cards.isEmpty) {
      return HudEmptyState(
        key: const Key('empty-filtered'),
        title: '当前筛选无匹配卡片',
        message: '调整筛选条件或清空搜索，也可以直接录入一张新卡。',
        primaryLabel: '新增 SIM',
        primaryKey: const Key('filtered-empty-add'),
        onPrimary: () => _openForm(),
        secondaryActions: [
          OutlinedButton.icon(
            key: const Key('filtered-empty-reset'),
            onPressed: () => setState(() {
              _mediaFilter = null;
              _country = null;
              _slot = null;
              _tag = null;
              _planFilter = null;
              _kindFilter = null;
              _search.clear();
            }),
            icon: const Icon(Icons.filter_alt_off_outlined, size: 16),
            label: const Text('清空筛选'),
          ),
        ],
      );
    }
    final arranged = _arrange(cards);
    return LayoutBuilder(builder: (context, c) {
      final cols = math.max(1, ((c.maxWidth + 16) / (380 + 16)).floor());
      final w = (c.maxWidth - 16 * (cols - 1)) / cols;
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (arranged.active.isNotEmpty) ...[
          _orderBar(),
          const SizedBox(height: 10),
          Wrap(
            key: const Key('vault-active'),
            spacing: 16,
            runSpacing: 16,
            children: [
              for (final card in arranged.active)
                SizedBox(width: w, child: _draggableCard(card, w)),
            ],
          ),
        ],
        _expiredGroup(arranged.expired, w),
      ]);
    });
  }

  /// 「按到期日排序」 or, after a drag, 「手动排序」 with the way back.
  Widget _orderBar() {
    final h = context.hud;
    final manual = _manualOrder != null;
    return Row(key: const Key('order-bar'), children: [
      Icon(manual ? Icons.drag_indicator : Icons.sort, size: 16, color: h.dim),
      const SizedBox(width: 6),
      Expanded(
        child: Text(manual ? '手动排序 · 长按拖动调整' : '按到期日排序 · 长按卡片可拖动排序',
            style: TextStyle(fontSize: 12, color: h.muted)),
      ),
      if (manual)
        TextButton.icon(
          key: const Key('restore-auto-order'),
          onPressed: _restoreAutoOrder,
          icon: const Icon(Icons.restart_alt, size: 16),
          label: const Text('恢复按到期排序'),
        ),
    ]);
  }

  /// Long-press a card to lift it, drop it on another card to take its
  /// place. The order is saved and wins over deadline sorting.
  Widget _draggableCard(SimCard card, double width) => DragTarget<String>(
        key: Key('drop-${card.id}'),
        onWillAcceptWithDetails: (d) {
          final dragged = _cards.where((c) => c.id == d.data).firstOrNull;
          // 当地 cards stay pinned above the rest: only reorder within a group.
          return dragged != null &&
              dragged.id != card.id &&
              _isLocal(dragged) == _isLocal(card);
        },
        onAcceptWithDetails: (d) => _reorder(d.data, card.id),
        builder: (context, candidates, _) => LongPressDraggable<String>(
          key: Key('drag-${card.id}'),
          data: card.id,
          hapticFeedbackOnStart: true,
          feedback: _dragFeedback(card, width),
          childWhenDragging: Opacity(opacity: .3, child: _flipCard(card)),
          child: DecoratedBox(
            position: DecorationPosition.foreground,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(18),
              border: candidates.isEmpty
                  ? null
                  : Border.all(color: context.hud.sky, width: 2),
            ),
            child: _flipCard(card),
          ),
        ),
      );

  Widget _dragFeedback(SimCard c, double width) => Material(
        color: Colors.transparent,
        child: Opacity(
          opacity: .9,
          child: SizedBox(width: width, child: _peekBody(c)),
        ),
      );

  /// Expired cards: greyed, in their own group after every live card.
  Widget _expiredGroup(List<SimCard> expired, double width) {
    if (expired.isEmpty) return const SizedBox.shrink();
    final h = context.hud;
    return Padding(
      key: const Key('expired-group'),
      padding: const EdgeInsets.only(top: 22),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          Icon(Icons.history_toggle_off, size: 16, color: h.rose),
          const SizedBox(width: 6),
          Text('已过期 · ${expired.length} 张',
              style: TextStyle(
                  fontSize: 13, fontWeight: FontWeight.w800, color: h.rose)),
          const SizedBox(width: 8),
          Expanded(
            child: Text('打开护照查看宽限期与恢复办法',
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 11.5, color: h.dim)),
          ),
        ]),
        const SizedBox(height: 10),
        Wrap(spacing: 16, runSpacing: 16, children: [
          for (final card in expired)
            SizedBox(
              key: Key('expired-${card.id}'),
              width: width,
              child: ColorFiltered(
                  colorFilter: _greyscale,
                  child: Opacity(opacity: .75, child: _flipCard(card))),
            ),
        ]),
      ]),
    );
  }

  /// Mobile: 卡叠 ⇄ 续费清单, switched by tapping the dots or a horizontal
  /// swipe on the dots bar / the card area's edge strips only, so vertical
  /// scrolling and tapping cards never trigger it.
  Widget _vaultPager(List<SimCard> filtered) {
    final h = context.hud;
    void go(int page) {
      if (page == _vaultPage) return;
      Haptics.tick();
      setState(() => _vaultPage = page);
    }

    void dragStart(DragStartDetails _) => _pagerDrag = 0;
    void dragUpdate(DragUpdateDetails d) => _pagerDrag += d.primaryDelta ?? 0;
    void dragEnd(DragEndDetails d) {
      final v = d.primaryVelocity ?? 0;
      if (_pagerDrag < -40 || v < -300) go(1);
      if (_pagerDrag > 40 || v > 300) go(0);
    }

    Widget edge(String side) => GestureDetector(
          key: Key('vault-edge-$side'),
          behavior: HitTestBehavior.translucent,
          onHorizontalDragStart: dragStart,
          onHorizontalDragUpdate: dragUpdate,
          onHorizontalDragEnd: dragEnd,
          child: const SizedBox(width: 22),
        );

    Widget dot(int i, String label) {
      final on = _vaultPage == i;
      return InkWell(
        key: Key('vault-dot-$i'),
        borderRadius: BorderRadius.circular(12),
        onTap: () => go(i),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            AnimatedContainer(
              duration: Motion.of(context, Motion.short),
              curve: Motion.spatialFastCurve,
              width: on ? 18 : 7,
              height: 7,
              child: AnimatedContainer(
                duration: Motion.of(context, Motion.micro),
                curve: Motion.effectsFastCurve,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(4),
                  color: on ? h.sky : h.dim.withValues(alpha: .6),
                ),
              ),
            ),
            const SizedBox(width: 6),
            Text(label,
                style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: on ? FontWeight.w800 : FontWeight.w500,
                    color: on ? null : h.muted)),
          ]),
        ),
      );
    }

    final page = _vaultPage == 0
        ? KeyedSubtree(
            key: const ValueKey('vault-page-stack'),
            child: _stackMode && filtered.isNotEmpty
                ? _stackWithExpired(filtered)
                : _gallery(filtered))
        : KeyedSubtree(
            key: const ValueKey('vault-page-renewal'),
            child: _renewalList(filtered));
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      GestureDetector(
        key: const Key('vault-pager-dots'),
        behavior: HitTestBehavior.translucent,
        onHorizontalDragStart: dragStart,
        onHorizontalDragUpdate: dragUpdate,
        onHorizontalDragEnd: dragEnd,
        child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
          dot(0, '卡叠'),
          const SizedBox(width: 8),
          dot(1, '续费清单'),
        ]),
      ),
      const SizedBox(height: 8),
      Stack(children: [
        AnimatedSwitcher(
          duration: Motion.of(context, Motion.medium),
          transitionBuilder: (child, a) {
            final fromRight = child.key == const ValueKey('vault-page-renewal');
            return SlideTransition(
              position: Tween(
                      begin: Offset(fromRight ? .25 : -.25, 0),
                      end: Offset.zero)
                  .animate(
                      CurvedAnimation(parent: a, curve: Motion.spatialCurve)),
              child: FadeTransition(
                  opacity:
                      CurvedAnimation(parent: a, curve: Motion.effectsCurve),
                  child: child),
            );
          },
          layoutBuilder: (current, previous) => Stack(
              alignment: Alignment.topCenter,
              children: [...previous, if (current != null) current]),
          child: page,
        ),
        Positioned(left: 0, top: 0, bottom: 0, child: edge('left')),
        Positioned(right: 0, top: 0, bottom: 0, child: edge('right')),
      ]),
    ]);
  }

  Widget _stackWithExpired(List<SimCard> cards) {
    final arranged = _arrange(cards);
    return LayoutBuilder(
      builder: (context, c) =>
          Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (arranged.active.isNotEmpty) _cardStack(arranged.active),
        _expiredGroup(arranged.expired, c.maxWidth),
      ]),
    );
  }

  /// 续费清单: every tracked card by deadline, what to do and a check-in.
  Widget _renewalList(List<SimCard> cards) {
    final h = context.hud;
    final arranged = _arrange(cards);
    final due = [
      for (final c in arranged.active)
        if (c.hasDeadline) c
    ]..sort(compareByDeadline);
    Widget row(SimCard c, {bool expired = false}) {
      final days = c.daysRemaining();
      final color =
          expired ? h.rose : (c.hasDeadline ? h.tierColor(c.urgency()) : h.dim);
      return Padding(
        key: Key('renewal-${c.id}'),
        padding: const EdgeInsets.only(bottom: 8),
        child: GlassPanel(
          solid: true,
          radius: 14,
          padding: const EdgeInsets.fromLTRB(12, 10, 6, 10),
          child: Row(children: [
            FlagText(c.countryCode, size: 16),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(children: [
                      Flexible(
                        child: Text(c.carrierName,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                                fontWeight: FontWeight.w800, fontSize: 14)),
                      ),
                      if (_isLocal(c)) ...[
                        const SizedBox(width: 6),
                        KindBadge('当地', color: h.emerald),
                      ],
                    ]),
                    const SizedBox(height: 2),
                    Text(
                        c.keepAliveAction.isEmpty
                            ? c.keepAliveType.label
                            : c.keepAliveAction,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 11.5, color: h.muted)),
                  ]),
            ),
            const SizedBox(width: 8),
            Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
              Text(days < 0 ? '过期 ${-days} 天' : '剩 $days 天',
                  style: Hud.cardDays.copyWith(fontSize: 12.5, color: color)),
              Text(DateFormat('MM-dd').format(c.effectiveDeadline),
                  style: Hud.mono.copyWith(fontSize: 10.5, color: h.dim)),
            ]),
            if (!expired && c.keepAliveEnabled)
              IconButton(
                key: Key('renewal-checkin-${c.id}'),
                tooltip: '保号打卡',
                onPressed: () => _checkIn(c),
                icon: Icon(Icons.check_circle_outline, color: h.emerald),
              )
            else if (expired)
              IconButton(
                key: Key('renewal-passport-${c.id}'),
                tooltip: '宽限期与恢复',
                onPressed: () => showPassport(context, c),
                icon: Icon(Icons.menu_book_outlined, color: h.rose),
              ),
          ]),
        ),
      );
    }

    return Column(
      key: const Key('renewal-list'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (due.isEmpty && arranged.expired.isEmpty)
          HudEmptyState(
            key: const Key('empty-renewal'),
            title: '没有需要续费的卡',
            message: '当前没有开启保号或套餐到期追踪的卡片，新增一张即可自动提醒。',
            primaryLabel: '新增 SIM',
            primaryKey: const Key('renewal-empty-add'),
            onPrimary: () => _openForm(),
          ),
        for (final c in due) row(c),
        if (arranged.expired.isNotEmpty) ...[
          const SizedBox(height: 8),
          Text('已过期 · ${arranged.expired.length} 张',
              style: TextStyle(
                  fontSize: 12.5, fontWeight: FontWeight.w800, color: h.rose)),
          const SizedBox(height: 8),
          for (final c in arranged.expired)
            ColorFiltered(
                colorFilter: _greyscale, child: row(c, expired: true)),
        ],
      ],
    );
  }

  /// First run / everything archived: dot-matrix globe + Bento illustration
  /// with one-sentence guidance and direct actions (never a dead end).
  Widget _emptyVault() => HudEmptyState(
        key: const Key('empty-vault'),
        title: '卡库还是空的',
        message: '录入第一张卡，点阵地球、雷达和 15 槽载体矩阵就会亮起来。',
        primaryLabel: '添加第一张卡',
        primaryKey: const Key('empty-add'),
        onPrimary: () => _openForm(),
        secondaryActions: [
          OutlinedButton.icon(
              key: const Key('empty-import'),
              onPressed: _openBackup,
              icon: const Icon(Icons.data_object),
              label: const Text('从 JSON 备份导入')),
          TextButton(
              key: const Key('empty-samples'),
              onPressed: () => _persist((_) => _freshSamples()),
              child: const Text('载入示例卡')),
        ],
      );

  /// Sample cards with ids that don't collide with archived cards, so
  /// reloading samples never hides an archived card's history.
  List<SimCard> _freshSamples() {
    final now = DateTime.now();
    final taken = {for (final c in _archive) c.id};
    return [
      for (final c in buildSeedCards(now))
        taken.contains(c.id)
            ? c.copyWith(id: '${c.id}-${now.microsecondsSinceEpoch}')
            : c
    ];
  }

  /// Phone wallet mode: one card pulled out, the rest stacked as 56dp strips
  /// (carrier + days left). Tapping a strip springs that card out.
  Widget _cardStack(List<SimCard> cards) {
    final open =
        cards.firstWhere((c) => c.id == _stackOpen, orElse: () => cards.first);
    final rest = [
      for (final c in cards)
        if (c.id != open.id) c
    ];
    return Column(
        key: const Key('card-stack'),
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          AnimatedSwitcher(
            duration: Motion.of(context, Motion.long),
            transitionBuilder: (child, a) => SizeTransition(
                sizeFactor:
                    CurvedAnimation(parent: a, curve: Motion.spatialSlowCurve),
                axisAlignment: -1,
                child: FadeTransition(
                    opacity:
                        CurvedAnimation(parent: a, curve: Motion.effectsCurve),
                    child: child)),
            child: KeyedSubtree(key: ValueKey(open.id), child: _flipCard(open)),
          ),
          const SizedBox(height: 10),
          for (final (i, c) in rest.indexed)
            Padding(
              padding: EdgeInsets.symmetric(horizontal: 6.0 * i.clamp(0, 3)),
              child: Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: _peek(c),
              ),
            ),
        ]);
  }

  Widget _peek(SimCard c) => Pressable(
        key: Key('peek-${c.id}'),
        onTap: () => setState(() => _stackOpen = c.id),
        child: _peekBody(c),
      );

  Widget _peekBody(SimCard c) {
    const p = HudPalette.dark;
    final days = c.daysRemaining();
    return ClipPath(
      clipper: const ChamferClipper(),
      child: Container(
        height: 56,
        padding: const EdgeInsets.only(left: 14, right: 34),
        decoration: BoxDecoration(
          gradient: LinearGradient(
              colors: brandGradient(c) ?? cardGradient(c.countryCode)),
        ),
        child: Row(children: [
          FlagText(c.countryCode, size: 14),
          const SizedBox(width: 4),
          Text(c.countryCode,
              style: Hud.mono.copyWith(
                  fontSize: 12, color: p.muted, fontWeight: FontWeight.w800)),
          const SizedBox(width: 10),
          Expanded(
            child: Text(c.carrierName,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                    color: Colors.white,
                    fontSize: 14,
                    fontWeight: FontWeight.w800)),
          ),
          if (_isLocal(c)) ...[
            KindBadge('当地', key: Key('peek-local-${c.id}'), color: p.emerald),
            const SizedBox(width: 6),
          ],
          if (c.planType == PlanType.postpaid) ...[
            KindBadge(PlanType.postpaid.label, color: p.amber),
            const SizedBox(width: 6),
          ],
          if (c.kind != CardKind.voice) ...[
            KindBadge(c.kindLabel, color: p.sky),
            const SizedBox(width: 6),
          ],
          Text(
              !c.hasDeadline
                  ? '无规则'
                  : days < 0
                      ? '过期 ${-days} 天'
                      : '剩 $days 天',
              style: Hud.cardDays.copyWith(
                  fontSize: 12,
                  color: c.hasDeadline ? p.tierColor(c.urgency()) : p.muted)),
          const SizedBox(width: 10),
          CountdownRing(card: c, size: 38, palette: p, showTier: false),
        ]),
      ),
    );
  }

  /// The one number that matters most: the nearest deadline, with a
  /// computed summary line and a direct check-in.
  Widget _hero() {
    final tracked = _cards.where((c) => c.hasDeadline).toList();
    if (tracked.isEmpty) return const SizedBox.shrink();
    final h = context.hud;
    final soon = (tracked
          ..sort((a, b) => a.effectiveDeadline.compareTo(b.effectiveDeadline)))
        .first;
    final d = soon.daysRemaining();
    final compact = Hud.isCompact(context);
    return GlassPanel(
      key: const Key('hero'),
      solid: true,
      radius: 18,
      padding: EdgeInsets.fromLTRB(14, 12, compact ? 8 : 14, 12),
      child: Row(children: [
        CountdownRing(card: soon, size: compact ? 58 : 64),
        const SizedBox(width: 14),
        Expanded(
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Wrap(
                crossAxisAlignment: WrapCrossAlignment.end,
                spacing: 10,
                children: [
                  Text(d < 0 ? '已过期 ${-d} 天' : '剩 $d 天',
                      key: const Key('hero-days'),
                      style: Hud.heroDays.copyWith(
                          fontSize: compact ? 30 : 36,
                          color: h.tierColor(soon.urgency()))),
                  Text('${soon.carrierName} · ${soon.actionVerb}',
                      style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                          color: h.fg)),
                ]),
            const SizedBox(height: 4),
            Text(smartSummary(_cards),
                key: const Key('smart-summary'),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12, color: h.muted)),
          ]),
        ),
        const SizedBox(width: 8),
        CheckInMorphButton(
          key: const Key('hero-checkin'),
          hero: true,
          checkedIn: isCheckedInToday(soon),
          label: '打卡',
          checkedLabel: '已打卡',
          onTap: () => _checkIn(soon),
        ),
      ]),
    );
  }
}

/// One computed sentence about upcoming deadlines for the home hero.
String smartSummary(List<SimCard> cards, {DateTime? now}) {
  if (cards.isEmpty) return '还没有卡片';
  cards = cards.where((c) => c.hasDeadline).toList();
  if (cards.isEmpty) return '没有需要保号或即将到期的卡';
  final soon = cards.reduce(
      (a, b) => b.effectiveDeadline.isBefore(a.effectiveDeadline) ? b : a);
  final d = soon.daysRemaining(now: now);
  final left = d < 0 ? '已过期 ${-d} 天' : '剩 $d 天';
  final n = cards.where((c) => c.daysRemaining(now: now) <= 30).length;
  return n > 0
      ? '$n 张卡 30 天内到期，最近的是 ${soon.carrierName} · $left'
      : '30 天内没有到期的卡，最近的是 ${soon.carrierName} · $left';
}

/// Loading placeholder: the page's block layout, gently pulsing.
class _Skeleton extends StatefulWidget {
  const _Skeleton();

  @override
  State<_Skeleton> createState() => _SkeletonState();
}

class _SkeletonState extends State<_Skeleton>
    with SingleTickerProviderStateMixin {
  late final _c = AnimationController(
      vsync: this, duration: const Duration(milliseconds: 1100));

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (Motion.reduced(context)) {
      _c.stop();
    } else if (!_c.isAnimating) {
      _c.repeat(reverse: true);
    }
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final h = context.hud;
    Widget block(double height) => Container(
          height: height,
          margin: const EdgeInsets.only(bottom: 14),
          decoration: BoxDecoration(
              color: h.line, borderRadius: BorderRadius.circular(18)),
        );
    return FadeTransition(
      key: const Key('skeleton'),
      opacity: Tween(begin: .45, end: 1.0)
          .animate(CurvedAnimation(parent: _c, curve: Motion.effectsSlowCurve)),
      child: ListView(
          physics: const NeverScrollableScrollPhysics(),
          padding: const EdgeInsets.all(16),
          children: [
            block(48),
            block(84),
            block(Hud.isCompact(context) ? 420 : 460),
            block(200),
          ]),
    );
  }
}

String _money(double v) => v.toStringAsFixed(v % 1 == 0 ? 0 : 2);

/// Field names that differ between two versions of a card, for the passport.
List<String> describeEdit(SimCard a, SimCard b) => [
      if (a.carrierName != b.carrierName) '运营商',
      if (a.phoneNumber != b.phoneNumber) '号码',
      if (a.countryCode != b.countryCode) '国家',
      if (a.mediaType != b.mediaType) '介质',
      if (a.isActive != b.isActive) '在线状态',
      if (a.planName != b.planName) '套餐',
      if (a.keepAliveAction != b.keepAliveAction) '保号动作',
      if (a.rechargeUrl != b.rechargeUrl ||
          a.carrierPresetId != b.carrierPresetId)
        '运营商预设',
      if (a.nextDeadlineDate != b.nextDeadlineDate) '死线',
      if (a.keepAliveCycleDays != b.keepAliveCycleDays) '周期',
      if (a.keepAliveType != b.keepAliveType) '保号类型',
      if (a.renewalBasis != b.renewalBasis) '续期算法',
      if (a.cycleCost != b.cycleCost ||
          a.currency != b.currency ||
          a.billingCycle != b.billingCycle)
        '资费',
      if (a.balance != b.balance) '余额',
      if (a.tags.join('|') != b.tags.join('|')) '标签',
      if (a.reminderOffsets.join('|') != b.reminderOffsets.join('|')) '提醒',
      if (a.profileName != b.profileName) 'Profile 昵称',
      if (a.estkSlotNumber != b.estkSlotNumber ||
          a.resolvedMediumId != b.resolvedMediumId ||
          a.hostName != b.hostName ||
          a.slotDetail != b.slotDetail ||
          a.locationType != b.locationType)
        '存放位置',
      if (a.iccid != b.iccid ||
          a.pin1 != b.pin1 ||
          a.puk1 != b.puk1 ||
          a.esimLpaCode != b.esimLpaCode)
        '卡背机密',
      if (a.boundServices.join('\n') != b.boundServices.join('\n')) '绑定服务',
      if (a.notes != b.notes) '备注',
      if (a.planType != b.planType) '预付/上台',
      if (a.keepAliveEnabled != b.keepAliveEnabled) '保号规则开关',
      if (a.kind != b.kind || a.customKind != b.customKind) '用途类型',
      if (a.source != b.source) '来源平台',
      if (a.dataTotalGb != b.dataTotalGb || a.dataUnlimited != b.dataUnlimited)
        '总流量',
      if (a.planStartDate != b.planStartDate ||
          a.planDays != b.planDays ||
          a.planEndDate != b.planEndDate)
        '套餐有效期',
    ];

const _greyscale = ColorFilter.matrix([
  0.2126, 0.7152, 0.0722, 0, 0, //
  0.2126, 0.7152, 0.0722, 0, 0, //
  0.2126, 0.7152, 0.0722, 0, 0, //
  0, 0, 0, 1, 0,
]);

class _BentoTile extends StatelessWidget {
  const _BentoTile({super.key, required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) => CustomPaint(
      foregroundPainter:
          GlassRimPainter(radius: 18, color: context.hud.glassRim),
      child: Container(
        padding: EdgeInsets.all(Hud.isCompact(context) ? 14 : 16),
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: context.hud.tileGradient,
          ),
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: context.hud.line),
          boxShadow: context.hud.glassShadow,
        ),
        child: Column(
            crossAxisAlignment: CrossAxisAlignment.start, children: children),
      ));
}

/// Owns its text controller so it outlives the dialog's exit animation.
class _SlotNicknameDialog extends StatefulWidget {
  const _SlotNicknameDialog({required this.slot, required this.card});

  final int slot;
  final SimCard card;

  @override
  State<_SlotNicknameDialog> createState() => _SlotNicknameDialogState();
}

class _SlotNicknameDialogState extends State<_SlotNicknameDialog> {
  late final _field = TextEditingController(text: widget.card.profileName);

  @override
  void dispose() {
    _field.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: Text('槽位 #${widget.slot} 昵称 · ${widget.card.carrierName}'),
        content: TextField(
          key: const Key('slot-nickname-field'),
          controller: _field,
          autofocus: true,
          maxLength: 12,
          decoration: const InputDecoration(hintText: '如：工作号'),
          onSubmitted: (v) => Navigator.pop(context, v),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context), child: const Text('取消')),
          FilledButton(
              key: const Key('slot-nickname-save'),
              onPressed: () => Navigator.pop(context, _field.text),
              child: const Text('保存')),
        ],
      );
}
