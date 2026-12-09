import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tap_tide/main.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    GoogleFonts.config.allowRuntimeFetching = false;
  });

  Future<void> load(WidgetTester tester) async {
    tester.view.physicalSize = const Size(900, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpWidget(const TapTideApp());
    await tester.pump();
  }

  Future<void> start(WidgetTester tester) async {
    await tester.tap(find.text('Start Game'));
    await tester.pump();
    for (var i = 0; i < 3; i++) {
      await tester.pump(const Duration(seconds: 1));
    }
  }

  Future<void> tile(WidgetTester tester, int number) async {
    await tester.tap(
      find.descendant(
        of: find.byType(GridView),
        matching: find.text('$number'),
      ),
    );
    await tester.pump();
  }

  dynamic state(WidgetTester tester) =>
      tester.state(find.byType(TapTideHomePage));

  testWidgets('loads and guards input during countdown', (tester) async {
    await load(tester);
    expect(find.text('Tap Tide'), findsOneWidget);
    await tester.tap(find.text('Start Game'));
    await tester.pump();
    await tile(tester, 2);
    expect(state(tester).score, 0);
    expect(state(tester).gameOver, false);
    expect(
      tester
          .widget<IconButton>(
            find.ancestor(
              of: find.byTooltip('Pause game'),
              matching: find.byType(IconButton),
            ),
          )
          .onPressed,
      isNull,
    );
    for (var i = 0; i < 3; i++) {
      await tester.pump(const Duration(seconds: 1));
    }
    expect(state(tester).gameStarted, true);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('pause blocks taps and preserves the partial timer tick', (
    tester,
  ) async {
    await load(tester);
    await start(tester);
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.byTooltip('Pause game'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 5));
    expect(state(tester).timeLeft, 20);
    final target = find.ancestor(
      of: find.descendant(of: find.byType(GridView), matching: find.text('2')),
      matching: find.byType(GestureDetector),
    );
    tester.widget<GestureDetector>(target.first).onTap!();
    await tester.pump();
    expect(state(tester).gameOver, false);
    await tester.tap(find.text('Resume Game'));
    await tester.pump();
    expect(state(tester).score, 0);
    expect(state(tester).nextExpected, 1);
    await tester.pump(const Duration(milliseconds: 599));
    expect(state(tester).timeLeft, 20);
    await tester.pump(const Duration(milliseconds: 1));
    expect(state(tester).timeLeft, 19);
    await tile(tester, 1);
    expect(state(tester).score, 1);
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 100));
      await tester.tap(find.byTooltip('Pause game'));
      await tester.pump(const Duration(seconds: 2));
      expect(state(tester).timeLeft, 19);
      await tester.tap(find.text('Resume Game'));
      await tester.pump();
    }
    expect(state(tester).score, 1);
    expect(state(tester).nextExpected, 2);
    await tester.pump(const Duration(milliseconds: 500));
    expect(state(tester).timeLeft, 18);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('wave scoring and repeated wrong-tile replays remain stable', (
    tester,
  ) async {
    await load(tester);
    await start(tester);
    for (var number = 1; number <= 9; number++) {
      await tile(tester, number);
    }
    expect(state(tester).score, 26);
    expect(state(tester).wavesCleared, 1);
    expect(state(tester).combo, 11);
    expect(state(tester).timeLeft, 20);
    for (var replay = 0; replay < 3; replay++) {
      await tile(tester, 2);
      await tester.pumpAndSettle();
      expect(find.text('Play Again'), findsOneWidget);
      await tester.tap(find.text('Play Again'));
      await tester.pumpAndSettle();
      for (var i = 0; i < 3; i++) {
        await tester.pump(const Duration(seconds: 1));
      }
      expect(state(tester).gameStarted, true);
      expect(state(tester).score, 0);
      expect(state(tester).nextExpected, 1);
    }
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('settings and backgrounding pause until explicit resume', (
    tester,
  ) async {
    await load(tester);
    await start(tester);
    await tester.tap(find.byTooltip('Settings'));
    await tester.pumpAndSettle();
    expect(state(tester).isPaused, true);
    await tester.pump(const Duration(seconds: 5));
    expect(state(tester).timeLeft, 20);
    Navigator.of(tester.element(find.text('Settings'))).pop();
    await tester.pumpAndSettle();
    await tester.tap(find.text('Resume Game'));
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    expect(state(tester).isPaused, true);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump(const Duration(seconds: 5));
    expect(state(tester).isPaused, true);
    expect(state(tester).timeLeft, 20);
    await tester.pumpWidget(const SizedBox());
  });

  for (final secondsElapsed in [0, 1, 2]) {
    testWidgets(
      'interrupt countdown at ${3 - secondsElapsed} and restart safely',
      (tester) async {
        await load(tester);
        await tester.tap(find.text('Start Game'));
        await tester.pump();
        for (var i = 0; i < secondsElapsed; i++) {
          await tester.pump(const Duration(seconds: 1));
        }
        await tester.pump(const Duration(milliseconds: 250));
        expect(state(tester).countdownValue, 3 - secondsElapsed);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        await tester.pump(const Duration(seconds: 30));
        expect(state(tester).gameStarted, false);
        expect(state(tester).isCountingDown, false);
        expect(state(tester).countdownValue, isNull);
        expect(state(tester).timeLeft, 20);
        expect(find.text('Play Again'), findsNothing);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pump(const Duration(seconds: 5));
        expect(state(tester).gameStarted, false);
        expect(find.text('Start Game'), findsOneWidget);
        await start(tester);
        expect(state(tester).gameStarted, true);
        expect(state(tester).timeLeft, 20);
        await tester.pump(const Duration(seconds: 1));
        expect(state(tester).timeLeft, 19);
        await tile(tester, 1);
        expect(state(tester).score, 1);
        await tester.pumpWidget(const SizedBox());
      },
    );
  }

  testWidgets('quick return cannot let an old countdown start the new round', (
    tester,
  ) async {
    await load(tester);
    await tester.tap(find.text('Start Game'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    await tester.tap(find.text('Start Game'));
    await tester.pump();
    expect(state(tester).countdownValue, 3);
    await tester.pump(const Duration(milliseconds: 500));
    expect(state(tester).countdownValue, 3);
    expect(state(tester).gameStarted, false);
    await tester.pump(const Duration(milliseconds: 500));
    expect(state(tester).countdownValue, 2);
    await tester.pump(const Duration(seconds: 1));
    expect(state(tester).countdownValue, 1);
    await tester.pump(const Duration(seconds: 1));
    expect(state(tester).gameStarted, true);
    expect(state(tester).timeLeft, 20);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('disposing during countdown cancels its pending timer', (
    tester,
  ) async {
    await load(tester);
    await tester.tap(find.text('Start Game'));
    await tester.pump();
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    expect(tester.takeException(), isNull);
  });

  testWidgets('timeout ends once and displays zero', (tester) async {
    await load(tester);
    await start(tester);
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(seconds: 1));
    }
    await tester.pumpAndSettle();
    expect(state(tester).timeLeft, 0);
    expect(find.text('Play Again'), findsOneWidget);
    await tester.pump(const Duration(seconds: 3));
    expect(find.text('Play Again'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });
}
