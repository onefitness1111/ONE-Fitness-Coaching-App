import "package:flutter/material.dart";
import "package:flutter_test/flutter_test.dart";
import "package:onefitness/core/theme/app_colors.dart";
import "package:onefitness/core/theme/app_theme.dart";
import "package:onefitness/core/widgets/success_ripple.dart";

Widget _app(Widget child, {bool reduceMotion = false, bool light = false}) {
  AppColors.apply(light ? AppPalette.light : AppPalette.dark);
  return MediaQuery(
    data: MediaQueryData(disableAnimations: reduceMotion),
    child: MaterialApp(
      theme: AppTheme.themeFor(
        light ? ThemeMode.light : ThemeMode.dark,
        light ? Brightness.light : Brightness.dark,
      ),
      home: Scaffold(body: child),
    ),
  );
}

class _TriggerHost extends StatelessWidget {
  const _TriggerHost({required this.event, required this.succeed});

  final SuccessRippleEvent event;
  final bool succeed;

  @override
  Widget build(BuildContext context) {
    return TextButton(
      onPressed: () {
        SuccessRipple.afterServer(
          context,
          confirmed: succeed,
          event: event,
          subtitle: "Sample Client",
        );
      },
      child: Text("Go ${event.name}"),
    );
  }
}

void main() {
  setUp(() {
    AppColors.apply(AppPalette.dark);
    SuccessRipple.resetForTest();
  });
  tearDown(() {
    SuccessRipple.resetForTest();
    AppColors.apply(AppPalette.dark);
  });

  test("past-tense titles match the four confirmed events", () {
    expect(successRippleTitle(SuccessRippleEvent.purchase), "Purchase complete");
    expect(successRippleTitle(SuccessRippleEvent.booking), "Session booked");
    expect(successRippleTitle(SuccessRippleEvent.workout), "Workout logged");
    expect(successRippleTitle(SuccessRippleEvent.nutrition), "Meal logged");
    expect(successRippleHolds(SuccessRippleEvent.purchase), isTrue);
    expect(successRippleHolds(SuccessRippleEvent.booking), isTrue);
    expect(successRippleHolds(SuccessRippleEvent.workout), isFalse);
    expect(successRippleHolds(SuccessRippleEvent.nutrition), isFalse);
  });

  for (final event in SuccessRippleEvent.values) {
    testWidgets("${event.name} shows the ripple after server success", (
      tester,
    ) async {
      await tester.pumpWidget(_app(_TriggerHost(event: event, succeed: true)));
      await tester.tap(find.text("Go ${event.name}"));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.byKey(SuccessRipple.overlayKey), findsOneWidget);
      if (!successRippleHolds(event)) {
        expect(find.text(successRippleTitle(event)), findsOneWidget);
        expect(find.text("Saving workout"), findsNothing);
        expect(find.text("Saving meal"), findsNothing);
      }
      await tester.pump(const Duration(milliseconds: 900));
      expect(find.text(successRippleTitle(event)), findsOneWidget);
      if (successRippleHolds(event)) {
        expect(find.byKey(SuccessRipple.doneKey), findsOneWidget);
        await tester.tap(find.byKey(SuccessRipple.doneKey));
        await tester.pump();
        expect(find.byKey(SuccessRipple.overlayKey), findsNothing);
      } else {
        expect(find.byKey(SuccessRipple.doneKey), findsNothing);
        await tester.pump(const Duration(milliseconds: 1200));
        expect(find.byKey(SuccessRipple.overlayKey), findsNothing);
      }
    });

    testWidgets("${event.name} stays hidden when the server fails", (
      tester,
    ) async {
      await tester.pumpWidget(_app(_TriggerHost(event: event, succeed: false)));
      await tester.tap(find.text("Go ${event.name}"));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byKey(SuccessRipple.overlayKey), findsNothing);
      expect(find.text(successRippleTitle(event)), findsNothing);
    });
  }

  testWidgets("reduce motion fades to the check and skips the ripple", (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(
        _TriggerHost(event: SuccessRippleEvent.purchase, succeed: true),
        reduceMotion: true,
      ),
    );
    await tester.tap(find.text("Go purchase"));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 320));
    expect(find.byKey(SuccessRipple.overlayKey), findsOneWidget);
    expect(find.text("Purchase complete"), findsOneWidget);
    expect(find.byKey(SuccessRipple.checkKey), findsOneWidget);
    expect(find.byKey(SuccessRipple.doneKey), findsOneWidget);
    await tester.tap(find.byKey(SuccessRipple.doneKey));
    await tester.pump();
    expect(find.byKey(SuccessRipple.overlayKey), findsNothing);
  });

  testWidgets("a second success while one ripple is showing does not double-fire", (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(
        Builder(
          builder: (context) {
            return TextButton(
              onPressed: () {
                SuccessRipple.afterServer(
                  context,
                  confirmed: true,
                  event: SuccessRippleEvent.booking,
                );
                SuccessRipple.afterServer(
                  context,
                  confirmed: true,
                  event: SuccessRippleEvent.booking,
                );
              },
              child: const Text("Book twice"),
            );
          },
        ),
      ),
    );
    await tester.tap(find.text("Book twice"));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.byKey(SuccessRipple.overlayKey), findsOneWidget);
    expect(SuccessRipple.isShowing, isTrue);
    await tester.tap(find.byKey(SuccessRipple.doneKey));
    await tester.pump();
    expect(SuccessRipple.isShowing, isFalse);
  });

  testWidgets("brief workout ripple dismisses on tap", (tester) async {
    await tester.pumpWidget(
      _app(_TriggerHost(event: SuccessRippleEvent.workout, succeed: true)),
    );
    await tester.tap(find.text("Go workout"));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    expect(find.byKey(SuccessRipple.overlayKey), findsOneWidget);
    await tester.tap(find.byKey(SuccessRipple.overlayKey));
    await tester.pump();
    expect(find.byKey(SuccessRipple.overlayKey), findsNothing);
  });

  testWidgets("light theme keeps the dark success card", (tester) async {
    await tester.pumpWidget(
      _app(
        _TriggerHost(event: SuccessRippleEvent.purchase, succeed: true),
        light: true,
      ),
    );
    await tester.tap(find.text("Go purchase"));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    final card = tester.widget<DecoratedBox>(find.byKey(SuccessRipple.cardKey));
    final decoration = card.decoration as BoxDecoration;
    expect(decoration.color, const Color(0xFF161617));
    await tester.tap(find.byKey(SuccessRipple.doneKey));
    await tester.pump();
  });
}
