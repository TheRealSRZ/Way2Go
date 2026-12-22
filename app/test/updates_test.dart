import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:way2go/src/json_store.dart';
import 'package:way2go/src/state/history.dart';
import 'package:way2go/src/state/providers.dart';
import 'package:way2go/src/state/settings.dart';
import 'package:way2go/src/state/updates.dart';
import 'package:way2go/src/update_check.dart';

import 'fake_backend.dart';
import 'helpers.dart';

const v3 = AppVersion(0, 3, 0);
const v4 = AppVersion(0, 4, 0);
const v5 = AppVersion(0, 5, 0);

/// A clock, a GitHub and a browser under the test's control.
class FakeWorld {
  DateTime now = DateTime.utc(2027, 1, 10, 12);
  AppVersion? latest = v4;
  int requests = 0;
  int opened = 0;
  bool browser = true;
  Error? error;

  /// While set, GitHub does not answer until it completes.
  Completer<void>? gate;

  JsonStore store = MemoryJsonStore();

  Future<AppVersion?> fetch() async {
    requests++;
    await gate?.future;
    if (error != null) throw error!;
    return latest;
  }

  List<Override> overrides({bool available = true}) => [
    appVersionProvider.overrideWithValue(v3),
    updateCheckAvailableProvider.overrideWithValue(available),
    updatesStoreProvider.overrideWithValue(store),
    updateFetcherProvider.overrideWithValue(fetch),
    changelogOpenerProvider.overrideWithValue(() async {
      opened++;
      return browser;
    }),
  ];
}

class BrokenStore extends MemoryJsonStore {
  @override
  Future<void> write(Object? value) => throw Exception('disk full');
}

final on = testSettings.copyWith(checkUpdates: true);

void main() {
  test('checking is off until the user turns it on, and is saved', () {
    expect(testSettings.checkUpdates, isFalse);
    // Settings saved by 0.2, which had no such setting, or by hand.
    expect(AppSettings.fromJson({'v': 2}, testSettings).checkUpdates, isFalse);
    expect(
      AppSettings.fromJson({'checkUpdates': 'yes'}, testSettings).checkUpdates,
      isFalse,
    );
    expect(AppSettings.fromJson(on.toJson(), testSettings), on);
  });

  group('checking', () {
    late FakeWorld world;
    setUp(() => world = FakeWorld());

    UpdatesNotifier start(AppSettings settings, {bool available = true}) {
      final container = ProviderContainer(
        overrides: [
          ...world.overrides(available: available),
          initialSettingsProvider.overrideWithValue(settings),
          clockProvider.overrideWithValue(() => world.now),
          backendProvider.overrideWithValue(FakeBackend()),
        ],
      );
      addTearDown(container.dispose);
      container.listen(updatesProvider, (_, _) {});
      return container.read(updatesProvider.notifier);
    }

    test('never happens by itself while the setting is off', () async {
      final updates = start(testSettings);
      for (var day = 0; day < 30; day++) {
        await updates.checkIfDue();
        world.now = world.now.add(const Duration(days: 1));
      }
      expect(world.requests, 0);
      expect((world.store as MemoryJsonStore).value, isNull);
    });

    test('happens at most once in 24 hours', () async {
      final updates = start(on);
      await Future.wait([updates.checkIfDue(), updates.checkIfDue()]);
      expect(world.requests, 1);
      world.now = world.now.add(const Duration(hours: 23, minutes: 59));
      await updates.checkIfDue();
      expect(world.requests, 1);
      world.now = world.now.add(const Duration(minutes: 1));
      await updates.checkIfDue();
      expect(world.requests, 2);
    });

    test('counts failed attempts, also after a restart', () async {
      world.latest = null;
      await start(on).checkIfDue();
      await start(on).checkIfDue();
      expect(world.requests, 1);
    });

    test('goes on after the clock was set back', () async {
      world.now = DateTime.utc(2099);
      await start(on).checkIfDue();
      world.now = DateTime.utc(2027);
      final updates = start(on);
      await updates.checkIfDue();
      await updates.checkIfDue();
      expect(world.requests, 2);
      // A small correction is no reason to ask again.
      world.now = world.now.subtract(const Duration(hours: 1));
      await updates.checkIfDue();
      expect(world.requests, 2);
    });

    test('does not happen when the attempt cannot be saved', () async {
      world.store = BrokenStore();
      final updates = start(on);
      await updates.checkIfDue();
      expect(world.requests, 0);
      expect(await updates.checkNow(), UpdateAnswer.newer);
    });

    test('works on request while the setting is off', () async {
      final updates = start(testSettings);
      expect(await updates.checkNow(), UpdateAnswer.newer);
      world.latest = v3;
      expect(await updates.checkNow(), UpdateAnswer.upToDate);
      world.latest = null;
      expect(await updates.checkNow(), UpdateAnswer.unreachable);
      expect(world.requests, 3);
    });

    test(
      'shares one request between an automatic and a manual check',
      () async {
        world.gate = Completer();
        final updates = start(on);
        final automatic = updates.checkIfDue();
        final manual = updates.checkNow();
        await pumpEventQueue();
        world.gate!.complete();
        await automatic;
        expect(await manual, UpdateAnswer.newer);
        expect(world.requests, 1);
      },
    );

    test('takes any error as no answer', () async {
      world.error = StateError('broken');
      expect(await start(on).checkNow(), UpdateAnswer.unreachable);
    });

    test('is not there in builds without it', () async {
      final updates = start(on, available: false);
      await updates.checkIfDue();
      expect(await updates.checkNow(), UpdateAnswer.unreachable);
      expect(world.requests, 0);
    });

    test('ignores saved nonsense', () async {
      world.store = MemoryJsonStore({
        'lastAttempt': 'yesterday',
        'latest': 'https://example.com',
        'dismissed': 7,
      });
      await start(on).checkIfDue();
      expect(world.requests, 1);
    });
  });

  group('the app', () {
    late FakeWorld world;
    setUp(() => world = FakeWorld());

    final card = find.byKey(const Key('update-card'));

    Future<void> pump(
      WidgetTester tester, {
      AppSettings settings = testSettings,
      JsonStore? settingsStore,
      bool available = true,
    }) async {
      await pumpApp(
        tester,
        settings: settings,
        settingsStore: settingsStore,
        clock: () => world.now,
        overrides: world.overrides(available: available),
      );
      await settle(tester);
    }

    /// As when the app is closed and opened again: nothing in memory survives.
    Future<void> restart(WidgetTester tester, {AppSettings? settings}) async {
      await tester.pumpWidget(const SizedBox());
      await pump(tester, settings: settings ?? on);
    }

    Future<void> resume(WidgetTester tester) async {
      for (final state in [
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
        AppLifecycleState.hidden,
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ]) {
        tester.binding.handleAppLifecycleStateChanged(state);
      }
      await settle(tester);
    }

    Future<void> openSettings(WidgetTester tester) async {
      await tester.tap(find.byTooltip('Settings'));
      await settle(tester);
    }

    /// Scrolls down to `finder` in the settings, then taps it.
    Future<void> tapSetting(WidgetTester tester, Finder finder) async {
      await tester.scrollUntilVisible(
        finder,
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pump();
      await tester.tap(finder);
      await settle(tester);
    }

    testWidgets('asks nobody while the setting is off', (tester) async {
      await pump(tester);
      for (var day = 0; day < 5; day++) {
        world.now = world.now.add(const Duration(days: 1));
        await resume(tester);
      }
      await restart(tester, settings: testSettings);
      await openSettings(tester);
      expect(world.requests, 0);
      expect(card, findsNothing);
    });

    testWidgets('looks at the start and when it comes back', (tester) async {
      world.latest = null;
      await pump(tester, settings: on);
      expect(world.requests, 1);
      expect(card, findsNothing);
      expect(find.byType(SnackBar), findsNothing);
      await resume(tester);
      expect(world.requests, 1);
      world
        ..now = world.now.add(const Duration(days: 1))
        ..latest = v4;
      await resume(tester);
      expect(world.requests, 2);
      expect(card, findsOneWidget);
    });

    testWidgets('shows the home screen without waiting', (tester) async {
      world.gate = Completer();
      await pump(tester, settings: on);
      expect(world.requests, 1);
      expect(find.text('Send to'), findsOneWidget);
      world.gate!.complete();
      await settle(tester);
      expect(card, findsOneWidget);
    });

    testWidgets('a dismissed version stays away, a newer one shows', (
      tester,
    ) async {
      await pump(tester, settings: on);
      expect(find.text('Way2Go 0.4.0 is out'), findsOneWidget);
      // Still there after a restart that did not ask again.
      await restart(tester);
      expect(world.requests, 1);
      expect(card, findsOneWidget);

      await tester.tap(find.text('Dismiss'));
      await settle(tester);
      expect(card, findsNothing);
      world.now = world.now.add(const Duration(days: 2));
      await restart(tester);
      expect(world.requests, 2);
      expect(card, findsNothing);

      world
        ..now = world.now.add(const Duration(days: 2))
        ..latest = v5;
      await restart(tester);
      expect(find.text('Way2Go 0.5.0 is out'), findsOneWidget);
    });

    testWidgets('the card goes away once that version is installed', (
      tester,
    ) async {
      world.store = MemoryJsonStore({
        'lastAttempt': world.now.toIso8601String(),
        'latest': '0.3.0',
      });
      await pump(tester, settings: on);
      expect(world.requests, 0);
      expect(card, findsNothing);
    });

    testWidgets('opens the changelog, or says where it is', (tester) async {
      await pump(tester, settings: on);
      await tester.tap(find.text("See what's new"));
      await settle(tester);
      expect(world.opened, 1);
      expect(find.byType(SnackBar), findsNothing);
      world.browser = false;
      await tester.tap(find.text("See what's new"));
      await settle(tester);
      expect(find.textContaining('way2go.fyi/changelog'), findsOneWidget);
    });

    testWidgets(
      'turning the setting on checks, turning it off hides the card',
      (tester) async {
        final saved = MemoryJsonStore();
        await pump(tester, settingsStore: saved);
        await openSettings(tester);
        final toggle = find.byKey(const Key('check-updates-switch'));
        await tapSetting(tester, toggle);
        expect(world.requests, 1);
        expect((saved.value! as Map)['checkUpdates'], isTrue);
        await tester.pageBack();
        await settle(tester);
        expect(card, findsOneWidget);

        await openSettings(tester);
        await tapSetting(tester, toggle);
        expect((saved.value! as Map)['checkUpdates'], isFalse);
        await tester.pageBack();
        await settle(tester);
        expect(card, findsNothing);
        expect(world.requests, 1);
      },
    );

    testWidgets('Check now answers in place while the setting is off', (
      tester,
    ) async {
      await pump(tester);
      await openSettings(tester);
      final button = find.text('Check now');
      world.gate = Completer();
      await tapSetting(tester, button);
      expect(find.text('Version 0.3.0 is installed'), findsOneWidget);
      expect(find.text('Asking GitHub…'), findsOneWidget);
      await tester.tap(button);
      world.gate!.complete();
      await settle(tester);
      expect(world.requests, 1);
      expect(find.textContaining('Way2Go 0.4.0 is out.'), findsOneWidget);
      expect(find.text("See what's new"), findsOneWidget);

      world.latest = null;
      await tapSetting(tester, button);
      expect(find.textContaining('could not reach GitHub'), findsOneWidget);
      expect(find.text("See what's new"), findsNothing);

      world.latest = v3;
      await tapSetting(tester, button);
      expect(find.text('You have the newest version'), findsOneWidget);
    });

    testWidgets('has no trace of it in builds without it', (tester) async {
      await pump(tester, settings: on, available: false);
      await openSettings(tester);
      await tester.scrollUntilVisible(
        find.text('Way2Go 0.3.0'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('Updates'), findsNothing);
      expect(find.text('Check now'), findsNothing);
      expect(world.requests, 0);
    });
  });
}
