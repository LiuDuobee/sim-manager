import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sim_manager/features/cards/flip_sim_card.dart';
import 'package:sim_manager/features/cards/holo_sheen.dart';
import 'package:sim_manager/features/hud/empty_state.dart';
import 'package:sim_manager/features/hud/hud_theme.dart';
import 'package:sim_manager/features/hud/motion.dart';
import 'package:sim_manager/features/hud/shape_controls.dart';
import 'package:sim_manager/main.dart';
import 'package:sim_manager/pages/home_page.dart';
import 'package:sim_manager/services/sim_repository.dart';
import 'package:sim_manager/services/widget_snapshot.dart';

SimCard _card({
  String id = 'c1',
  String carrier = 'giffgaff',
  String phone = '+44 7700 900198',
  int days = 12,
  int cycle = 180,
  bool hasRule = true,
  DateTime? now,
}) {
  final ref = dateOnly(now ?? DateTime.now());
  return SimCard(
    id: id,
    carrierName: carrier,
    countryCode: 'GB',
    mediaType: MediaType.physical,
    phoneNumber: phone,
    planName: 'Pay As You Go',
    nextDeadlineDate: addDays(ref, days),
    keepAliveCycleDays: cycle,
    keepAliveAction: hasRule ? '发短信' : '',
    keepAliveEnabled: hasRule,
    planType: hasRule ? PlanType.prepaid : PlanType.postpaid,
    kind: CardKind.voice,
  );
}

Widget _wrap(Widget child, {bool reduced = false, Size? size}) {
  final app = MaterialApp(
    theme: buildHudTheme(HudPalette.dark),
    home: Scaffold(body: Center(child: child)),
  );
  if (!reduced && size == null) return app;
  return MediaQuery(
    data: MediaQueryData(
      size: size ?? const Size(800, 600),
      disableAnimations: reduced,
    ),
    child: app,
  );
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('Item 8: Holographic card face', () {
    test('normalizeCardPointer maps center to 0 and clamps edges', () {
      const size = Size(200, 100);
      expect(normalizeCardPointer(const Offset(100, 50), size), Offset.zero);
      expect(
          normalizeCardPointer(const Offset(0, 0), size), const Offset(-1, -1));
      expect(normalizeCardPointer(const Offset(200, 100), size),
          const Offset(1, 1));
      expect(normalizeCardPointer(const Offset(500, -100), size),
          const Offset(1, -1));
      expect(
          normalizeCardPointer(const Offset(10, 10), Size.zero), Offset.zero);
    });

    test('holoSheenFor stays quiet at rest, restrained on pointer/flip', () {
      final rest = holoSheenFor(pointerNorm: null, flipProgress: 0);
      expect(rest.intensity, 0);

      final hover =
          holoSheenFor(pointerNorm: const Offset(.8, -.4), flipProgress: 0);
      expect(hover.intensity, greaterThan(0));
      expect(hover.intensity, lessThanOrEqualTo(1.0));
      expect(hover.x, greaterThan(0));
      final left =
          holoSheenFor(pointerNorm: const Offset(-.8, .4), flipProgress: 0);
      expect(left.x, lessThan(0));

      final midFlip = holoSheenFor(pointerNorm: null, flipProgress: .5);
      expect(midFlip.intensity, greaterThan(.3));
      expect(midFlip.intensity, lessThanOrEqualTo(1.0));
    });

    testWidgets(
        'FlipSimCard shows holo sheen normally and hides under reduced motion',
        (t) async {
      final c = _card();
      await t.pumpWidget(_wrap(SizedBox(
        width: 340,
        child: FlipSimCard(
          card: c,
          onCheckIn: () {},
          onEdit: () {},
          onDelete: () {},
          onExportIcs: () {},
        ),
      )));
      expect(find.byType(HoloSheenOverlay), findsOneWidget);

      // Hover updates tilt intensity without throwing.
      final gesture = await t.createGesture(kind: PointerDeviceKind.mouse);
      await gesture.addPointer(location: Offset.zero);
      addTearDown(gesture.removePointer);
      await gesture.moveTo(
          t.getCenter(find.byType(FlipSimCard)) + const Offset(60, -20));
      await t.pump();
      final overlay = t.widget<HoloSheenOverlay>(find.byType(HoloSheenOverlay));
      expect(overlay.tilt.intensity, greaterThan(0));

      // Reduced motion disables the holographic overlay completely.
      await t.pumpWidget(_wrap(
        SizedBox(
          width: 340,
          child: FlipSimCard(
            card: c,
            onCheckIn: () {},
            onEdit: () {},
            onDelete: () {},
            onExportIcs: () {},
          ),
        ),
        reduced: true,
      ));
      expect(find.byType(HoloSheenOverlay), findsNothing);
    });
  });

  group('Item 9: Motion discipline (spatial vs effects)', () {
    test('spatial springs overshoot gently and settle to 1', () {
      for (final curve in const [
        Motion.spatialFastCurve,
        Motion.spatialCurve,
        Motion.spatialSlowCurve,
      ]) {
        expect(curve.transform(0), 0);
        expect(curve.transform(1), 1);
        var maxVal = 0.0;
        for (var i = 1; i < 100; i++) {
          final v = curve.transform(i / 100);
          if (v > maxVal) maxVal = v;
        }
        expect(maxVal, greaterThan(1.0),
            reason: 'Spatial spring should have subtle rebound');
        expect(maxVal, lessThan(1.2),
            reason: 'Spatial spring overshoot should stay restrained');
      }
    });

    test('effects springs are critically damped and never overshoot', () {
      for (final s in const [
        Motion.effectsFast,
        Motion.effectsDefault,
        Motion.effectsSlow,
      ]) {
        final critical = 2 * math.sqrt(s.mass * s.stiffness);
        expect(s.damping, closeTo(critical, 1e-6));
      }
      for (final curve in const [
        Motion.effectsFastCurve,
        Motion.effectsCurve,
        Motion.effectsSlowCurve,
      ]) {
        expect(curve.transform(0), 0);
        expect(curve.transform(1), 1);
        for (var i = 1; i < 200; i++) {
          final v = curve.transform(i / 200);
          expect(v, lessThanOrEqualTo(1.0 + 1e-6),
              reason: 'Effects curve must not overshoot');
          expect(v, greaterThanOrEqualTo(-1e-6));
        }
      }
    });
  });

  group('Item 10: Emphasis budget & shape language', () {
    testWidgets(
        'CheckInMorphButton morphs from rounded rect to capsule + check',
        (t) async {
      var checked = false;
      await t.pumpWidget(_wrap(StatefulBuilder(
        builder: (_, setState) => CheckInMorphButton(
          hero: true,
          checkedIn: checked,
          label: '打卡',
          checkedLabel: '已打卡',
          onTap: () => setState(() => checked = true),
        ),
      )));

      expect(find.byIcon(Icons.check_rounded), findsNothing);
      expect(find.text('打卡'), findsOneWidget);

      await t.tap(find.byType(CheckInMorphButton));
      await t.pumpAndSettle();

      expect(find.byIcon(Icons.check_rounded), findsOneWidget);
      expect(find.text('已打卡'), findsOneWidget);
    });

    testWidgets('MorphFilterChip shows checkmark and morphs on selection',
        (t) async {
      var sel = false;
      await t.pumpWidget(_wrap(StatefulBuilder(
        builder: (_, setState) => MorphFilterChip(
          label: '实体卡',
          selected: sel,
          onTap: () => setState(() => sel = !sel),
        ),
      )));

      expect(find.byIcon(Icons.check_rounded), findsNothing);
      await t.tap(find.byType(MorphFilterChip));
      await t.pumpAndSettle();
      expect(find.byIcon(Icons.check_rounded), findsOneWidget);
    });

    testWidgets('Hero days is largest metric and hero check-in morphs on tap',
        (t) async {
      t.view.physicalSize = const Size(1440, 1000);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);

      final repo = SimRepository();
      await repo.save([_card(id: 'urgent', days: 8)]);

      await t.pumpWidget(SimVaultApp(
        home: HomePage(
          repository: repo,
          atlasLoader: () async => const [],
        ),
      ));
      for (var i = 0; i < 6; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }

      final heroDays = t.widget<Text>(find.byKey(const Key('hero-days')));
      expect(heroDays.style?.fontSize, greaterThanOrEqualTo(36));
      expect(heroDays.style?.fontFeatures,
          contains(const FontFeature.tabularFigures()));

      // Before check-in: pending rounded rect.
      final beforeBtn =
          t.widget<CheckInMorphButton>(find.byKey(const Key('hero-checkin')));
      expect(beforeBtn.checkedIn, isFalse);

      // Tap check-in -> morphs to checked capsule with checkmark.
      await t.tap(find.byKey(const Key('hero-checkin')));
      for (var i = 0; i < 6; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }

      final afterBtn =
          t.widget<CheckInMorphButton>(find.byKey(const Key('hero-checkin')));
      expect(afterBtn.checkedIn, isTrue);
    });
  });

  group('Item 11: Tabular numerals & unified empty states', () {
    test('all Hud numeric styles use tabular figures', () {
      for (final style in const [
        Hud.mono,
        Hud.heroDays,
        Hud.tileMetric,
        Hud.cardDays,
      ]) {
        expect(
            style.fontFeatures, contains(const FontFeature.tabularFigures()));
      }
      expect(Hud.heroDays.fontWeight, FontWeight.w900);
    });

    testWidgets('empty vault and filtered empty use HudEmptyState with actions',
        (t) async {
      t.view.physicalSize = const Size(1600, 3000);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);

      final repo = SimRepository();
      await repo.save(const []);

      await t.pumpWidget(SimVaultApp(
        home: HomePage(
          repository: repo,
          atlasLoader: () async => const [],
        ),
      ));
      for (var i = 0; i < 6; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }

      expect(find.byKey(const Key('empty-vault')), findsOneWidget);
      expect(find.byType(DotGlobeIllustration), findsWidgets);
      expect(find.byKey(const Key('empty-add')), findsOneWidget);

      // Load sample cards, then search for an unmatched query -> filtered empty.
      await t.tap(find.byKey(const Key('empty-samples')));
      for (var i = 0; i < 6; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }

      await t.enterText(find.byType(TextField).first, 'NO_MATCH_9999');
      for (var i = 0; i < 4; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }

      expect(find.byKey(const Key('empty-filtered')), findsOneWidget);
      expect(find.byKey(const Key('filtered-empty-add')), findsOneWidget);
      expect(find.byKey(const Key('filtered-empty-reset')), findsOneWidget);

      await t.tap(find.byKey(const Key('filtered-empty-reset')));
      for (var i = 0; i < 4; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(find.byKey(const Key('empty-filtered')), findsNothing);
    });
  });

  group('Item 12: Android App Widget snapshot & bridge', () {
    test('phoneTail4 extracts last 4 digits cleanly', () {
      expect(phoneTail4('+44 7700 900198'), '0198');
      expect(phoneTail4('138-0013-8000'), '8000');
      expect(phoneTail4('123'), '123');
      expect(phoneTail4(''), '—');
      expect(phoneTail4('---'), '—');
    });

    test('buildWidgetSnapshot selects 3 nearest tracked cards', () {
      final now = DateTime(2026, 12, 10);
      final cards = [
        _card(id: 'far', carrier: 'Far', days: 120, now: now),
        _card(id: 'norule', carrier: 'Postpaid', hasRule: false, now: now),
        _card(
            id: 'soon',
            carrier: 'Soon',
            phone: '+852 5123 4567',
            days: 5,
            now: now),
        _card(
            id: 'mid',
            carrier: 'Mid',
            phone: '+1 206 555 0199',
            days: 30,
            now: now),
        _card(
            id: 'third',
            carrier: 'Third',
            phone: '+81 90 1111 2222',
            days: 55,
            now: now),
      ];

      final snap = buildWidgetSnapshot(cards, now: now);
      expect(snap.map((e) => e.id).toList(), ['soon', 'mid', 'third']);
      expect(snap.first.tail4, '4567');
      expect(snap.first.days, 5);
      expect(snap.first.tier, 'P1');

      final raw = encodeWidgetSnapshot(cards, now: now);
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      expect(decoded['version'], 1);
      expect((decoded['items'] as List).length, 3);
      final roundTrip = WidgetCardEntry.fromJson(
          (decoded['items'] as List).first as Map<String, dynamic>);
      expect(roundTrip?.carrier, 'Soon');
      expect(roundTrip?.tail4, '4567');
    });

    testWidgets(
        'HomePage syncs snapshot on load and check-in via HomeWidgetBridge',
        (t) async {
      t.view.physicalSize = const Size(1600, 3000);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);

      final calls = <MethodCall>[];
      const ch = MethodChannel('simvault/widget_test');
      t.binding.defaultBinaryMessenger.setMockMethodCallHandler(ch,
          (call) async {
        calls.add(call);
        if (call.method == 'initialCardId') return 'c1';
        return null;
      });
      addTearDown(() =>
          t.binding.defaultBinaryMessenger.setMockMethodCallHandler(ch, null));

      final repo = SimRepository();
      await repo.save([_card(id: 'c1', days: 10)]);

      await t.pumpWidget(SimVaultApp(
        home: HomePage(
          repository: repo,
          atlasLoader: () async => const [],
          widgetBridge: HomeWidgetBridge(channel: ch, enabled: true),
        ),
      ));
      for (var i = 0; i < 6; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }

      final updates = calls.where((c) => c.method == 'updateSnapshot').toList();
      expect(updates, isNotEmpty);
      final firstJson =
          jsonDecode((updates.first.arguments as Map)['json'] as String)
              as Map<String, dynamic>;
      expect((firstJson['items'] as List).length, 1);

      // Trigger a check-in -> pushes a fresh snapshot.
      await t.tap(find.byKey(const Key('hero-checkin')));
      for (var i = 0; i < 6; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      final afterUpdates =
          calls.where((c) => c.method == 'updateSnapshot').toList();
      expect(afterUpdates.length, greaterThan(updates.length));
      // Drain the 2s card focus highlight timer from initialCardId.
      await t.pump(const Duration(seconds: 3));
    });
  });
}
