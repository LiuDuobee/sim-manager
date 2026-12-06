import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sim_manager/features/cards/card_photo_scan.dart';
import 'package:sim_manager/features/cards/flip_sim_card.dart';
import 'package:sim_manager/features/cards/keepalive_section.dart';
import 'package:sim_manager/features/cards/lifeline.dart';
import 'package:sim_manager/features/globe/topojson.dart';
import 'package:sim_manager/features/hud/hud_theme.dart';
import 'package:sim_manager/main.dart';
import 'package:sim_manager/pages/home_page.dart';
import 'package:sim_manager/pages/sim_form_page.dart';
import 'package:sim_manager/services/card_photo_parser.dart';
import 'package:sim_manager/services/carrier_presets.dart';
import 'package:sim_manager/services/iccid.dart';
import 'package:sim_manager/services/keepalive_assistant.dart';
import 'package:sim_manager/services/seed_cards.dart';
import 'package:sim_manager/services/sim_repository.dart';
import 'package:sim_manager/services/vault_order.dart';

/// v3.5.0 PR-C: vault ordering, 卡叠 ⇄ 续费清单, lifeline, 保号助手,
/// photo recognition, 「我现在在」 and grace guidance.
void main() {
  final atlas = decodeWorldAtlas(
      File('assets/geo/countries-110m.json').readAsStringSync());
  final now = DateTime.now();
  final today = dateOnly(now);

  Future<void> frames(WidgetTester tester, [int n = 4]) async {
    for (var i = 0; i < n; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  SimCard seed(String id) => buildSeedCards(now).firstWhere((c) => c.id == id);

  /// Seeds with [deadlines] (id → days from today) overriding the samples.
  Future<void> store(Map<String, int> deadlines,
      {Map<String, Object> prefs = const {}}) async {
    final cards = [
      for (final c in buildSeedCards(now))
        deadlines.containsKey(c.id)
            ? c.copyWith(
                nextDeadlineDate: addDays(today, deadlines[c.id]!),
                lastKeepAliveDate: addDays(today, deadlines[c.id]! - 30))
            : c
    ];
    SharedPreferences.setMockInitialValues({
      SimRepository.storageKey: SimCard.encodeList(cards),
      SimRepository.seededKey: true,
      ...prefs,
    });
  }

  Future<void> pumpApp(WidgetTester tester,
      {bool phone = false, bool reduceMotion = false}) async {
    tester.view.physicalSize =
        phone ? const Size(1080, 2400) : const Size(1600, 3000);
    tester.view.devicePixelRatio = phone ? 2.625 : 1;
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        FakeAccessibilityFeatures(disableAnimations: reduceMotion);
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    await tester.pumpWidget(
        SimVaultApp(home: HomePage(atlasLoader: () async => atlas)));
    await tester.pump();
    await frames(tester, 2);
  }

  List<String> idsIn(WidgetTester tester, String key) => [
        for (final w in tester.widgetList<FlipSimCard>(find.descendant(
            of: find.byKey(Key(key)), matching: find.byType(FlipSimCard))))
          w.card.id
      ];

  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('C1 vault order', () {
    SimCard due(String id, int days, {String country = 'GB'}) =>
        seed('sim-gb-giffgaff').copyWith(
            id: id,
            countryCode: country,
            nextDeadlineDate: addDays(today, days),
            lastKeepAliveDate: addDays(today, days - 30));

    test('live cards by deadline ascending, expired in their own group', () {
      final a = arrangeVault([
        due('late', 40),
        due('gone-long', -30),
        due('soon', 3),
        due('gone', -2),
        due('mid', 10),
      ], now: now);
      expect([for (final c in a.active) c.id], ['soon', 'mid', 'late']);
      expect([for (final c in a.expired) c.id], ['gone', 'gone-long']);
    });

    test('manual order wins; unknown (new) cards follow by deadline', () {
      final a = arrangeVault(
          [due('a', 5), due('b', 9), due('c', 20), due('new', 1)],
          manualOrder: ['c', 'a', 'b'], now: now);
      expect([for (final c in a.active) c.id], ['c', 'a', 'b', 'new']);
    });

    test('manual order never pulls an expired card back into the list', () {
      final a = arrangeVault([due('a', 5), due('x', -1)],
          manualOrder: ['x', 'a'], now: now);
      expect([for (final c in a.active) c.id], ['a']);
      expect([for (final c in a.expired) c.id], ['x']);
    });

    test('moveInOrder takes the target slot in both directions', () {
      expect(moveInOrder(['a', 'b', 'c', 'd'], 'd', 'b'), ['a', 'd', 'b', 'c']);
      expect(moveInOrder(['a', 'b', 'c', 'd'], 'a', 'c'), ['b', 'c', 'a', 'd']);
      expect(moveInOrder(['a', 'b'], 'zz', 'a'), ['a', 'b']);
    });

    testWidgets('home defaults to deadline order', (tester) async {
      await pumpApp(tester);
      final ids = idsIn(tester, 'vault-active');
      expect(ids.take(3), ['sim-us-tmobile', 'sim-cn-cmcc', 'sim-gb-giffgaff']);
      final cards = await SimRepository().load();
      final days = [
        for (final id in ids)
          cards.firstWhere((c) => c.id == id).daysRemaining()
      ];
      expect(days, [...days]..sort());
      expect(find.byKey(const Key('restore-auto-order')), findsNothing);
      expect(find.byKey(const Key('expired-group')), findsNothing);
    });

    testWidgets('expired cards are greyed in a separate group at the end',
        (tester) async {
      await store({'sim-cn-cmcc': -3});
      await pumpApp(tester);
      expect(idsIn(tester, 'vault-active'), isNot(contains('sim-cn-cmcc')));
      expect(idsIn(tester, 'expired-group'), ['sim-cn-cmcc']);
      expect(
          find.ancestor(
              of: find.byKey(const ValueKey('flip-card-sim-cn-cmcc')),
              matching: find.byType(ColorFiltered)),
          findsWidgets);
      final group = tester.getTopLeft(find.byKey(const Key('expired-group')));
      for (final id in idsIn(tester, 'vault-active')) {
        expect(tester.getTopLeft(find.byKey(ValueKey('flip-card-$id'))).dy,
            lessThan(group.dy));
      }
    });

    testWidgets('long-press drag reorders, persists and can be undone',
        (tester) async {
      await pumpApp(tester);
      final from = tester
          .getCenter(find.byKey(const ValueKey('flip-card-sim-hk-clubsim')));
      final to = tester
          .getCenter(find.byKey(const ValueKey('flip-card-sim-us-tmobile')));
      final g = await tester.startGesture(from);
      await tester.pump(kLongPressTimeout + const Duration(milliseconds: 100));
      await g.moveTo(Offset.lerp(from, to, .5)!);
      await tester.pump();
      await g.moveTo(to);
      await tester.pump();
      await g.up();
      await frames(tester);
      expect(idsIn(tester, 'vault-active').first, 'sim-hk-clubsim');
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getStringList(HomePage.manualOrderPrefsKey)!.first,
          'sim-hk-clubsim');

      await tester.tap(find.byKey(const Key('restore-auto-order')));
      await frames(tester);
      expect(idsIn(tester, 'vault-active').first, 'sim-us-tmobile');
      expect(prefs.getStringList(HomePage.manualOrderPrefsKey), isNull);
      expect(find.byKey(const Key('restore-auto-order')), findsNothing);
    });

    testWidgets('saved manual order is restored on launch', (tester) async {
      SharedPreferences.setMockInitialValues({
        HomePage.manualOrderPrefsKey: [
          'sim-jp-rakuten',
          'sim-gb-giffgaff',
        ],
      });
      await pumpApp(tester);
      expect(idsIn(tester, 'vault-active').take(3),
          ['sim-jp-rakuten', 'sim-gb-giffgaff', 'sim-us-tmobile']);
      expect(find.byKey(const Key('restore-auto-order')), findsOneWidget);
    });

    testWidgets('drops never cross the 当地 group boundary', (tester) async {
      SharedPreferences.setMockInitialValues(
          {HomePage.hereRegionPrefsKey: 'GB'});
      await pumpApp(tester);
      final from = tester
          .getCenter(find.byKey(const ValueKey('flip-card-sim-hk-clubsim')));
      final to = tester
          .getCenter(find.byKey(const ValueKey('flip-card-sim-gb-giffgaff')));
      final g = await tester.startGesture(from);
      await tester.pump(kLongPressTimeout + const Duration(milliseconds: 100));
      await g.moveTo(Offset.lerp(from, to, .5)!);
      await tester.pump();
      await g.moveTo(to);
      await tester.pump();
      await g.up();
      await frames(tester);
      expect(idsIn(tester, 'vault-active').first, 'sim-gb-giffgaff');
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getStringList(HomePage.manualOrderPrefsKey), isNull);
    });
  });

  group('C2 phone 卡叠 ⇄ 续费清单', () {
    Future<void> toVault(WidgetTester tester) async {
      await tester.ensureVisible(find.byKey(const Key('vault-pager-dots')));
      await frames(tester);
    }

    testWidgets('dots show the page and switch on tap', (tester) async {
      await pumpApp(tester, phone: true);
      await toVault(tester);
      expect(find.byKey(const Key('vault-dot-0')), findsOneWidget);
      expect(find.byKey(const Key('vault-dot-1')), findsOneWidget);
      expect(find.byKey(const Key('renewal-list')), findsNothing);
      await tester.tap(find.byKey(const Key('vault-dot-1')));
      await frames(tester, 6);
      expect(find.byKey(const Key('renewal-list')), findsOneWidget);
      expect(find.byKey(const Key('renewal-sim-us-tmobile')), findsOneWidget);
      expect(find.byKey(const Key('renewal-checkin-sim-us-tmobile')),
          findsOneWidget);
      await tester.tap(find.byKey(const Key('vault-dot-0')));
      await frames(tester, 6);
      expect(find.byKey(const Key('renewal-list')), findsNothing);
    });

    testWidgets('horizontal swipe on the edge strip / dots switches pages',
        (tester) async {
      await pumpApp(tester, phone: true);
      await toVault(tester);
      await tester.dragFrom(
          tester.getTopLeft(find.byKey(const Key('vault-edge-right'))) +
              const Offset(11, 80),
          const Offset(-120, 0));
      await frames(tester, 6);
      expect(find.byKey(const Key('renewal-list')), findsOneWidget);
      await tester.drag(
          find.byKey(const Key('vault-pager-dots')), const Offset(120, 0));
      await frames(tester, 6);
      expect(find.byKey(const Key('renewal-list')), findsNothing);
    });

    testWidgets('vertical drags scroll; swiping across a card does not switch',
        (tester) async {
      await pumpApp(tester, phone: true);
      await toVault(tester);
      final scroll = tester
          .widget<SingleChildScrollView>(find.byKey(const Key('mobile-scroll')))
          .controller!;
      final before = scroll.offset;
      await tester.dragFrom(
          tester.getTopLeft(find.byKey(const Key('vault-edge-left'))) +
              const Offset(11, 80),
          const Offset(0, -200));
      await frames(tester, 6);
      expect(scroll.offset, isNot(before));
      expect(find.byKey(const Key('renewal-list')), findsNothing);
      final card = find.byKey(const ValueKey('flip-card-sim-us-tmobile'));
      await tester.ensureVisible(card);
      await frames(tester);
      await tester.dragFrom(tester.getCenter(card), const Offset(-150, 0));
      await frames(tester, 6);
      expect(find.byKey(const Key('renewal-list')), findsNothing);
    });

    testWidgets('renewal list puts expired cards last', (tester) async {
      await store({'sim-us-tmobile': -1});
      await pumpApp(tester, phone: true);
      await toVault(tester);
      await tester.tap(find.byKey(const Key('vault-dot-1')));
      await frames(tester, 6);
      expect(find.byKey(const Key('renewal-passport-sim-us-tmobile')),
          findsOneWidget);
      final expired =
          tester.getTopLeft(find.byKey(const Key('renewal-sim-us-tmobile'))).dy;
      final live =
          tester.getTopLeft(find.byKey(const Key('renewal-sim-cn-cmcc'))).dy;
      expect(expired, greaterThan(live));
    });

    testWidgets('rule-less data plans get no keep-alive check-in',
        (tester) async {
      final cards = [
        for (final c in buildSeedCards(now))
          c.id == 'sim-hk-clubsim'
              ? c.copyWith(
                  kind: CardKind.data,
                  keepAliveEnabled: false,
                  planEndDate: () => addDays(today, 10))
              : c
      ];
      SharedPreferences.setMockInitialValues({
        SimRepository.storageKey: SimCard.encodeList(cards),
        SimRepository.seededKey: true,
      });
      await pumpApp(tester, phone: true);
      await toVault(tester);
      await tester.tap(find.byKey(const Key('vault-dot-1')));
      await frames(tester, 6);
      expect(find.byKey(const Key('renewal-sim-hk-clubsim')), findsOneWidget);
      expect(find.byKey(const Key('renewal-checkin-sim-hk-clubsim')),
          findsNothing);
      expect(
          find.byKey(const Key('renewal-checkin-sim-cn-cmcc')), findsOneWidget);
    });

    testWidgets('a Time River jump returns to the card stack', (tester) async {
      await pumpApp(tester, phone: true);
      await toVault(tester);
      await tester.tap(find.byKey(const Key('vault-dot-1')));
      await frames(tester, 6);
      expect(find.byKey(const Key('renewal-list')), findsOneWidget);
      final chip = find
          .descendant(
              of: find.byKey(const Key('time-river')),
              matching: find.byWidgetPredicate((w) =>
                  w.key is ValueKey<String> &&
                  (w.key! as ValueKey<String>).value.startsWith('river-sim-')))
          .first;
      final id = RegExp(r'^river-(.+)-(deadline|reminder)-\d+$')
          .firstMatch((tester.widget(chip).key! as ValueKey<String>).value)!
          .group(1)!;
      await tester.ensureVisible(chip);
      await frames(tester);
      await tester.tap(chip);
      await frames(tester, 10);
      expect(find.byKey(const Key('renewal-list')), findsNothing);
      expect(
          find.byKey(ValueKey('flip-card-$id')).hitTestable(), findsOneWidget);
      await tester.pump(const Duration(seconds: 3));
    });
  });

  group('C3 lifeline', () {
    LifelinePainter painterOf(WidgetTester tester, String id) => tester
        .widget<CustomPaint>(find.descendant(
            of: find.byKey(Key('lifeline-$id')),
            matching: find.byType(CustomPaint)))
        .painter! as LifelinePainter;

    test('pulse speeds up at ≤ 7 days', () {
      Lifeline at(int d) => Lifeline(
          used: .5, daysLeft: d, color: Colors.green, warning: Colors.red);
      expect(at(8).urgent, isFalse);
      expect(at(8).period, Lifeline.calmPeriod);
      expect(at(7).urgent, isTrue);
      expect(at(7).period, Lifeline.urgentPeriod);
      expect(Lifeline.urgentPeriod, lessThan(Lifeline.calmPeriod));
    });

    for (final phone in [false, true]) {
      testWidgets('replaces the bar on ${phone ? 'phone' : 'desktop'} cards',
          (tester) async {
        await store({'sim-us-tmobile': 5, 'sim-cn-cmcc': 26});
        await pumpApp(tester, phone: phone);
        expect(find.byType(LinearProgressIndicator), findsNothing);
        final urgent = painterOf(tester, 'sim-us-tmobile');
        expect(urgent.animating, isTrue);
        expect(urgent.color, HudPalette.dark.rose);
        expect(urgent.used, greaterThan(0));
        expect(urgent.used, lessThan(1));
        await tester.pump(const Duration(milliseconds: 350));
        expect(painterOf(tester, 'sim-us-tmobile').pulse, isNot(urgent.pulse));
        final calm = painterOf(tester, 'sim-cn-cmcc');
        expect(calm.color, isNot(HudPalette.dark.rose));
        expect(
            tester
                .widget<Lifeline>(find.byKey(const Key('lifeline-sim-cn-cmcc')))
                .period,
            Lifeline.calmPeriod);
      });
    }

    testWidgets('Reduce Motion renders it static', (tester) async {
      await store({'sim-us-tmobile': 5});
      await pumpApp(tester, reduceMotion: true);
      final p = painterOf(tester, 'sim-us-tmobile');
      expect(p.animating, isFalse);
      expect(p.pulse, 0);
      await tester.pump(const Duration(milliseconds: 350));
      expect(painterOf(tester, 'sim-us-tmobile').pulse, 0);
    });
  });

  group('C4 保号助手', () {
    test('templates only where the rule says one SMS is enough', () {
      expect(smsTemplateFor(seed('sim-gb-giffgaff')), isNotNull);
      expect(
          smsTemplateFor(
              seed('sim-gb-giffgaff').copyWith(carrierPresetId: 'vodafone-uk')),
          isNotNull);
      for (final id in ['povo2', 'cmcc', 'tmobile-paygo', 'club-sim', 'ais']) {
        expect(
            smsTemplateFor(
                seed('sim-gb-giffgaff').copyWith(carrierPresetId: id)),
            isNull,
            reason: id);
      }
      for (final t in keepAliveSmsTemplates) {
        expect(presetById(t.presetId)!.action, contains('短信'));
      }
    });

    test('sms: URI pre-fills number and percent-encoded body', () {
      final u = smsUri('+44 7700-900 123', 'keep alive 保号');
      expect(u.scheme, 'sms');
      expect(u.path, '+447700900123');
      expect(u.toString(), contains('body=keep%20alive%20'));
      expect(u.queryParameters['body'], 'keep alive 保号');
    });

    test('24-month matrix counts check-ins and top-ups per month', () {
      final base = DateTime(2026, 12, 6);
      final card = seed('sim-gb-giffgaff').copyWith(events: [
        CardEvent(at: DateTime(2026, 12, 1), type: CardEventType.checkIn),
        CardEvent(at: DateTime(2026, 12, 3), type: CardEventType.topUp),
        CardEvent(at: DateTime(2025, 1, 9), type: CardEventType.checkIn),
        CardEvent(at: DateTime(2024, 12, 9), type: CardEventType.checkIn),
        CardEvent(at: DateTime(2026, 6, 9), type: CardEventType.edit),
      ]);
      final m = activityByMonth(card, now: base);
      expect(m, hasLength(24));
      expect(m.first.month, DateTime(2025, 1));
      expect(m.last.month, DateTime(2026, 12));
      expect(m.last.count, 2);
      expect(m.first.count, 1);
      expect(m.where((e) => e.count > 0), hasLength(2));
    });

    testWidgets('去发短信 only opens the SMS app with a draft', (tester) async {
      final launched = <Uri>[];
      final old = smsLauncher;
      smsLauncher = (u) async {
        launched.add(u);
        return true;
      };
      addTearDown(() => smsLauncher = old);
      final card = seed('sim-gb-giffgaff').copyWith(events: [
        CardEvent(at: today, type: CardEventType.checkIn),
      ]);
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 2.625;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(SimVaultApp(home: PassportPage(card: card)));
      await frames(tester, 8);
      expect(find.byKey(const Key('keepalive-assistant')), findsOneWidget);
      final ym = '${today.year}-${today.month.toString().padLeft(2, '0')}';
      expect(find.byKey(Key('activity-$ym-on')), findsOneWidget);
      await tester.ensureVisible(find.byKey(const Key('keepalive-sms')));
      await tester.tap(find.byKey(const Key('keepalive-sms')));
      await frames(tester);
      expect(launched, hasLength(1));
      expect(launched.single.scheme, 'sms');
      expect(launched.single.path,
          card.phoneNumber.replaceAll(RegExp(r'[^\d+]'), ''));
      expect(launched.single.queryParameters['body'],
          contains('SIMVault keep-alive'));
      expect(find.byKey(const Key('grace-guide')), findsNothing);
    });

    testWidgets('no template: explains instead of offering a button',
        (tester) async {
      await tester.pumpWidget(
          SimVaultApp(home: PassportPage(card: seed('sim-cn-cmcc'))));
      await frames(tester, 8);
      expect(find.byKey(const Key('keepalive-no-template')), findsOneWidget);
      expect(find.byKey(const Key('keepalive-sms')), findsNothing);
      expect(find.byKey(const Key('activity-matrix')), findsOneWidget);
    });
  });

  group('C5 photo recognition', () {
    final iccid = () {
      for (var d = 0; d < 10; d++) {
        if (luhnValid('8944110068256270054$d')) return '8944110068256270054$d';
      }
      throw StateError('unreachable');
    }();

    test('parses number, ICCID and carrier from OCR text', () {
      final r = parseCardPhotoText('giffgaff\nfree SIM\n'
          'Your number: 07700 900123\n'
          'ICCID ${iccid.substring(0, 10)} ${iccid.substring(10)}\n');
      expect(r.iccid, iccid);
      expect(r.phone, '07700900123');
      expect(r.carrier, 'giffgaff');
      expect(r.presetId, 'giffgaff');
      expect(r.countryCode, 'GB');
    });

    test('Chinese carrier keywords and + numbers', () {
      final r = parseCardPhotoText('中国移动 China Mobile\n+86 138 0013 8000');
      expect(r.carrier, '中国移动');
      expect(r.countryCode, 'CN');
      expect(r.phone, '+8613800138000');
      expect(r.iccid, isNull);
    });

    test('nothing recognisable is empty', () {
      expect(parseCardPhotoText('hello world 12').isEmpty, isTrue);
    });

    test('PUK / PIN lines are never taken for the number', () {
      final r = parseCardPhotoText(
          'giffgaff\nPUK number: 12345678\nPIN1 0000\nPhone: 07700 900123');
      expect(r.phone, '07700900123');
      final sameLine =
          parseCardPhotoText('Phone 07700 900123   PUK 12345678\nPIN 0000');
      expect(sameLine.phone, '07700900123');
      final pukFirst = parseCardPhotoText('PUK 12345678   Phone 07700 900123');
      expect(pukFirst.phone, '07700900123');
      final noteAfter = parseCardPhotoText('12345678 (PUK)\n07700 900123');
      expect(noteAfter.phone, '07700900123');
      final noteSameLine = parseCardPhotoText('12345678 (PUK)   07700 900123');
      expect(noteSameLine.phone, '07700900123');
      for (final text in [
        'Phone 07700 900123 (PUK): 12345678',
        'Phone 07700 900123 PIN: 1234',
        '07700 900123 (PUK): 12345678',
        'PUK number: 12345678\n07700 900123',
        'Phone: 12345678 (PUK)\n07700 900123',
        'Phone: 12345678 (PUK)   07700 900123',
      ]) {
        expect(parseCardPhotoText(text).phone, '07700900123', reason: text);
      }
    });

    test('a label after the number counts too', () {
      final r = parseCardPhotoText('Batch 20240101\n07700 900123 MSISDN');
      expect(r.phone, '07700900123');
    });

    test('a brand sold abroad keeps the number\'s country, not the preset', () {
      final india = parseCardPhotoText('Vodafone\n+91 98765 43210');
      expect(india.carrier, 'Vodafone');
      expect(india.countryCode, isNull);
      expect(india.presetId, isNull);
      final uk = parseCardPhotoText('Vodafone\n+44 7700 900123');
      expect(uk.countryCode, 'GB');
      expect(uk.presetId, 'vodafone-uk');
    });

    Future<void> openForm(WidgetTester tester) async {
      tester.view.physicalSize = const Size(1600, 3000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(const MaterialApp(home: SimFormPage()));
      await tester.pump();
    }

    String fieldText(WidgetTester tester, String key) => tester
        .widget<TextField>(find.descendant(
            of: find.byKey(Key(key)), matching: find.byType(TextField)))
        .controller!
        .text;

    testWidgets('fills the form for confirmation, saves nothing',
        (tester) async {
      final old = cardPhotoReader;
      ImageSourceRecord? used;
      cardPhotoReader = (s) async {
        used = ImageSourceRecord(s.name);
        return 'giffgaff\nTel 07700 900123\n$iccid';
      };
      addTearDown(() => cardPhotoReader = old);
      await openForm(tester);
      await tester.tap(find.byKey(const Key('photo-recognize')));
      await frames(tester);
      expect(find.text('仅在本机识别，照片不上传、不联网'), findsOneWidget);
      await tester.tap(find.byKey(const Key('photo-gallery')));
      await frames(tester);
      expect(used!.name, 'gallery');
      expect(fieldText(tester, 'field-carrier'), 'giffgaff');
      expect(fieldText(tester, 'field-phone'), '07700900123');
      expect(fieldText(tester, 'field-iccid'), iccid);
      expect(find.text('已填入识别结果，请核对后再保存'), findsOneWidget);
      expect(find.byType(SimFormPage), findsOneWidget);
    });

    testWidgets('recognizer failure keeps manual input', (tester) async {
      final old = cardPhotoReader;
      cardPhotoReader = (_) async => throw Exception('camera permission');
      addTearDown(() => cardPhotoReader = old);
      await openForm(tester);
      await tester.tap(find.byKey(const Key('photo-recognize')));
      await frames(tester);
      await tester.tap(find.byKey(const Key('photo-camera')));
      await frames(tester);
      expect(find.text('识别失败（可能未授予相机/相册权限），请手动填写'), findsOneWidget);
      await tester.enterText(find.byKey(const Key('field-phone')), '123');
      expect(fieldText(tester, 'field-phone'), '123');
    });

    testWidgets('unsupported platform falls back to manual input',
        (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      expect(cardPhotoOcrSupported, isFalse);
      var called = false;
      final old = cardPhotoReader;
      cardPhotoReader = (_) async {
        called = true;
        return '';
      };
      addTearDown(() => cardPhotoReader = old);
      await openForm(tester);
      await tester.tap(find.byKey(const Key('photo-recognize')));
      await frames(tester);
      expect(find.text('当前平台不支持本地识别，请手动填写'), findsOneWidget);
      expect(called, isFalse);
      debugDefaultTargetPlatformOverride = null;
    });

    test('no network or upload code in the photo path', () {
      for (final f in [
        'lib/features/cards/card_photo_scan.dart',
        'lib/services/card_photo_parser.dart',
      ]) {
        final src = File(f).readAsStringSync();
        expect(src, isNot(contains('http')), reason: f);
        expect(src, isNot(contains('dart:io')), reason: f);
      }
      // ML Kit's bundled telemetry uploader is stripped from the APK.
      final manifest =
          File('android/app/src/main/AndroidManifest.xml').readAsStringSync();
      expect(
          RegExp(r'cct\.CctBackendFactory"\s+tools:node="remove"')
              .hasMatch(manifest),
          isTrue);
    });
  });

  group('C6 我现在在', () {
    testWidgets('cards of the chosen region are pinned and badged',
        (tester) async {
      SharedPreferences.setMockInitialValues(
          {HomePage.hereRegionPrefsKey: 'GB'});
      await pumpApp(tester);
      expect(idsIn(tester, 'vault-active').first, 'sim-gb-giffgaff');
      expect(find.byKey(const Key('local-sim-gb-giffgaff')), findsOneWidget);
      expect(find.byKey(const Key('local-sim-us-tmobile')), findsNothing);
      expect(find.text('当地'), findsOneWidget);
    });

    testWidgets('set from settings via the region picker, then cleared',
        (tester) async {
      await pumpApp(tester);
      await tester.tap(find.byKey(const Key('open-settings')));
      await frames(tester, 8);
      expect(find.text('我现在在：未设置'), findsOneWidget);
      await tester.tap(find.byKey(const Key('here-region')));
      await frames(tester, 8);
      await tester.tap(find.byKey(const Key('region-HK')));
      await frames(tester, 8);
      expect(find.text('我现在在：中国香港'), findsOneWidget);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(HomePage.hereRegionPrefsKey), 'HK');
      expect(find.byKey(const Key('local-sim-hk-clubsim')), findsOneWidget);
      await tester.tap(find.byKey(const Key('here-clear')));
      await frames(tester, 8);
      expect(prefs.getString(HomePage.hereRegionPrefsKey), isNull);
      expect(find.byKey(const Key('local-sim-hk-clubsim')), findsNothing);
    });

    testWidgets('settings sheet scrolls on short landscape screens',
        (tester) async {
      SharedPreferences.setMockInitialValues({
        HomePage.manualOrderPrefsKey: ['sim-jp-rakuten'],
      });
      tester.view.physicalSize = const Size(1600, 3000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
          SimVaultApp(home: HomePage(atlasLoader: () async => atlas)));
      await tester.pump();
      await frames(tester, 2);
      tester.view.physicalSize = const Size(1600, 300);
      await frames(tester, 2);
      await tester.tap(find.byKey(const Key('open-settings')));
      await frames(tester, 8);
      expect(find.byKey(const Key('settings-restore-order')), findsOneWidget);
      await tester.ensureVisible(find.byKey(const Key('check-update')));
      await frames(tester, 4);
      expect(
          find.byKey(const Key('check-update')).hitTestable(), findsOneWidget);
    });

    test('no location permission is requested', () {
      final manifest =
          File('android/app/src/main/AndroidManifest.xml').readAsStringSync();
      expect(manifest, isNot(contains('LOCATION')));
      expect(File('pubspec.yaml').readAsStringSync(),
          isNot(contains('geolocator')));
    });
  });

  group('C7 grace info', () {
    test('only sourced presets carry grace info', () {
      for (final p in carrierPresets) {
        final g = p.grace;
        if (g == null) continue;
        expect(g.period, isNotEmpty, reason: p.id);
        expect(g.recovery, isNotEmpty, reason: p.id);
        expect(g.source, startsWith('https://'), reason: p.id);
      }
      expect(presetById('giffgaff')!.grace!.recovery, contains('30 天'));
      expect(presetById('povo2')!.grace!.period, contains('180'));
      for (final id in [
        'club-sim',
        'tmobile-paygo',
        'vodafone-uk',
        'ais',
        'cmcc'
      ]) {
        expect(presetById(id)!.grace, isNull, reason: id);
      }
    });

    testWidgets('expired card passport shows the guidance', (tester) async {
      final card = seed('sim-gb-giffgaff').copyWith(
          nextDeadlineDate: addDays(today, -4),
          lastKeepAliveDate: addDays(today, -200));
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 2.625;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(SimVaultApp(home: PassportPage(card: card)));
      await frames(tester, 8);
      expect(find.byKey(const Key('grace-guide')), findsOneWidget);
      expect(find.textContaining('PAC'), findsOneWidget);
      expect(find.textContaining('help.giffgaff.com'), findsOneWidget);
    });

    testWidgets('unknown grace info says so instead of guessing',
        (tester) async {
      final card = seed('sim-cn-cmcc').copyWith(
          nextDeadlineDate: addDays(today, -4),
          lastKeepAliveDate: addDays(today, -40));
      await tester.pumpWidget(SimVaultApp(home: PassportPage(card: card)));
      await frames(tester, 8);
      expect(find.byKey(const Key('grace-unknown')), findsOneWidget);
    });

    testWidgets('an expired data bundle alone gives no number-recovery advice',
        (tester) async {
      final card = seed('sim-gb-giffgaff').copyWith(
          kind: CardKind.data,
          keepAliveEnabled: false,
          planEndDate: () => addDays(today, -4));
      expect(card.daysRemaining(), lessThan(0));
      await tester.pumpWidget(SimVaultApp(home: PassportPage(card: card)));
      await frames(tester, 8);
      expect(find.byKey(const Key('grace-guide')), findsNothing);
      expect(find.byKey(const Key('grace-unknown')), findsNothing);
    });

    test('old JSON and backups decode unchanged (no new card fields)', () {
      final cards = buildSeedCards(now);
      final json = SimCard.encodeList(cards);
      final back = SimCard.decodeListPartial(json);
      expect(back.cards.map((c) => c.id), cards.map((c) => c.id));
      expect(json, isNot(contains('grace')));
    });
  });
}

class ImageSourceRecord {
  ImageSourceRecord(this.name);
  final String name;
}
