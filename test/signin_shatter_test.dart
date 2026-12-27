import "package:flutter/material.dart";
import "package:flutter_riverpod/flutter_riverpod.dart";
import "package:flutter_test/flutter_test.dart";
import "package:onefitness/core/motion/signin_shatter.dart";
import "package:onefitness/core/motion/signin_shatter_logic.dart";
import "package:onefitness/core/theme/app_colors.dart";
import "package:onefitness/core/theme/app_theme.dart";
import "package:onefitness/core/widgets/elastic_switch.dart";
import "package:onefitness/data/providers/client_providers.dart";
import "package:onefitness/data/providers/trainer_providers.dart";
import "package:shared_preferences/shared_preferences.dart";

Widget _app(Widget home, {bool reduceMotion = false}) {
  return MaterialApp(
    theme: AppTheme.current,
    home: MediaQuery(
      data: MediaQueryData(
        size: const Size(390, 844),
        disableAnimations: reduceMotion,
      ),
      child: home,
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    SignInShatterGate.instance.reset();
    AppColors.apply(AppPalette.dark);
  });

  tearDown(() {
    SignInShatterGate.instance.reset();
    AppColors.apply(AppPalette.dark);
  });

  group("3-stage state machine", () {
    test("tap mode waits, then advances exactly three stages", () {
      final machine = SignInShatterMachine(
        mode: SignInShatterMode.tap,
        reduceMotion: false,
      );
      expect(machine.phase, SignInShatterPhase.waiting);
      expect(machine.showPrompt, isTrue);
      expect(machine.acceptsTap, isTrue);
      expect(machine.advance(tapOrigin: const Offset(40, 80)), 1);
      expect(machine.origin, const Offset(40, 80));
      expect(machine.advance(), 2);
      expect(machine.advance(), 3);
      expect(machine.acceptsTap, isFalse);
      expect(machine.advance(), isNull);
      machine.beginShatter();
      expect(machine.phase, SignInShatterPhase.shattering);
      machine.complete();
      expect(machine.isFinished, isTrue);
    });

    test("auto mode starts cracking and ignores taps as the driver", () {
      final machine = SignInShatterMachine(
        mode: SignInShatterMode.auto,
        reduceMotion: false,
      );
      expect(machine.phase, SignInShatterPhase.cracking);
      expect(machine.acceptsTap, isFalse);
      expect(machine.showPrompt, isFalse);
      expect(machine.advance(), 1);
      expect(machine.advance(), 2);
      expect(machine.advance(), 3);
    });

    test("Reduce Motion skips the crack machine", () {
      final machine = SignInShatterMachine(
        mode: SignInShatterMode.tap,
        reduceMotion: true,
      );
      expect(machine.phase, SignInShatterPhase.fading);
      expect(machine.acceptsTap, isFalse);
      expect(machine.advance(), isNull);
    });

    test("network grows from a local cluster to the screen edges", () {
      const size = Size(390, 844);
      const origin = Offset(200, 360);
      final network = generateSignInShatterNetwork(origin: origin, size: size);
      expect(network.segmentsForStage(1), isNotEmpty);
      expect(
        network.segmentsForStage(3).length,
        greaterThan(network.segmentsForStage(1).length),
      );
      final stage1Max = network
          .segmentsForStage(1)
          .map((s) => s.distance)
          .reduce((a, b) => a > b ? a : b);
      final stage3Max = network
          .segmentsForStage(3)
          .map((s) => s.distance)
          .reduce((a, b) => a > b ? a : b);
      expect(stage3Max, greaterThan(stage1Max));
      expect(network.shards, isNotEmpty);
    });
  });

  group("settings persistence", () {
    test("defaults to on and stores an off toggle", () async {
      final prefs = SignInShatterPrefs();
      expect(await prefs.isEnabled(), isTrue);
      await prefs.setEnabled(false);
      expect(await prefs.isEnabled(), isFalse);
      await prefs.setEnabled(true);
      expect(await prefs.isEnabled(), isTrue);
    });

    testWidgets("settings toggle writes SharedPreferences", (tester) async {
      await tester.pumpWidget(_app(const Scaffold(body: SignInShatterSetting())));
      await tester.pumpAndSettle();
      expect(find.text("Sign-in shatter animation"), findsOneWidget);
      expect(find.byKey(const Key("signin-shatter-setting")), findsOneWidget);

      await tester.tap(find.byType(ElasticSwitch));
      await tester.pumpAndSettle();
      expect(await SignInShatterPrefs().isEnabled(), isFalse);
    });
  });

  group("overlay modes", () {
    testWidgets("3-tap mode shows the prompt and advances on each tap", (tester) async {
      var done = false;
      await tester.pumpWidget(_app(
        Stack(
          children: [
            const SignInShatterSampleDashboard(),
            SignInShatterOverlay(
              mode: SignInShatterMode.tap,
              onDone: () => done = true,
            ),
          ],
        ),
      ));
      await tester.pump();
      expect(find.text("Tap 3 times to enter"), findsOneWidget);
      expect(find.byKey(const Key("signin-shatter-prompt")), findsOneWidget);

      final overlay = tester.state<SignInShatterOverlayState>(
        find.byType(SignInShatterOverlay),
      );
      await tester.tapAt(const Offset(180, 320));
      await tester.pump();
      expect(overlay.debugMachine.stage, 1);
      expect(find.text("Tap 3 times to enter"), findsNothing);

      await tester.tapAt(const Offset(210, 400));
      await tester.pump();
      expect(overlay.debugMachine.stage, 2);

      await tester.tapAt(const Offset(160, 280));
      await tester.pump();
      expect(overlay.debugMachine.stage, 3);

      await tester.pump(const Duration(milliseconds: 160));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();
      expect(done, isTrue);
    });

    testWidgets("Face ID auto-crack fires all three stages without taps", (tester) async {
      var done = false;
      await tester.pumpWidget(_app(
        Stack(
          children: [
            const SignInShatterSampleDashboard(),
            SignInShatterOverlay(
              mode: SignInShatterMode.auto,
              onDone: () => done = true,
            ),
          ],
        ),
      ));
      await tester.pump();
      await tester.pump(); // post-frame auto start
      final overlay = tester.state<SignInShatterOverlayState>(
        find.byType(SignInShatterOverlay),
      );
      expect(overlay.debugMachine.stage, 1);
      expect(find.text("Tap 3 times to enter"), findsNothing);

      await tester.pump(const Duration(milliseconds: 400));
      expect(overlay.debugMachine.stage, 2);
      await tester.pump(const Duration(milliseconds: 400));
      expect(overlay.debugMachine.stage, 3);
      await tester.pump(const Duration(milliseconds: 160));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();
      expect(done, isTrue);
    });

    testWidgets("Reduce Motion fades without a tap prompt or shatter", (tester) async {
      var done = false;
      await tester.pumpWidget(_app(
        Stack(
          children: [
            const SignInShatterSampleDashboard(light: true),
            SignInShatterOverlay(
              mode: SignInShatterMode.tap,
              reduceMotion: true,
              onDone: () => done = true,
            ),
          ],
        ),
        reduceMotion: true,
      ));
      await tester.pump();
      expect(find.text("Tap 3 times to enter"), findsNothing);
      expect(find.byKey(const Key("signin-shatter-overlay")), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 220));
      await tester.pumpAndSettle();
      expect(done, isTrue);
    });
  });

  group("host gate", () {
    testWidgets("does not cover the dashboard on a warm resume with no pending sign-in", (tester) async {
      await tester.pumpWidget(ProviderScope(
        overrides: [
          clientSignedInProvider.overrideWith(_AlwaysClientSignedIn.new),
        ],
        child: _app(const SignInShatterHost(
          child: SignInShatterSampleDashboard(),
        )),
      ));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key("signin-shatter-overlay")), findsNothing);
      expect(find.text("Dashboard"), findsOneWidget);
    });

    testWidgets("pending tap sign-in covers the already-loaded dashboard", (tester) async {
      SignInShatterGate.instance.arm(SignInShatterMode.tap);
      await tester.pumpWidget(ProviderScope(
        overrides: [
          clientSignedInProvider.overrideWith(_AlwaysClientSignedIn.new),
        ],
        child: _app(const SignInShatterHost(
          child: SignInShatterSampleDashboard(),
        )),
      ));
      await tester.pump();
      await tester.pumpAndSettle();
      expect(find.byKey(const Key("signin-shatter-overlay")), findsOneWidget);
      expect(find.text("Tap 3 times to enter"), findsOneWidget);
    });

    testWidgets("settings off skips the overlay after sign-in", (tester) async {
      SharedPreferences.setMockInitialValues({kSignInShatterPrefKey: false});
      SignInShatterGate.instance.arm(SignInShatterMode.auto);
      await tester.pumpWidget(ProviderScope(
        overrides: [
          clientSignedInProvider.overrideWith(_AlwaysClientSignedIn.new),
        ],
        child: _app(const SignInShatterHost(
          child: SignInShatterSampleDashboard(),
        )),
      ));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key("signin-shatter-overlay")), findsNothing);
      expect(find.text("Dashboard"), findsOneWidget);
    });

    testWidgets("staff pending auto-crack waits until the host is signed in", (tester) async {
      SignInShatterGate.instance.arm(SignInShatterMode.auto);
      await tester.pumpWidget(ProviderScope(
        overrides: [
          trainerAuthProvider.overrideWith(_OwnerSignedIn.new),
        ],
        child: _app(const SignInShatterHost(
          child: SignInShatterSampleDashboard(),
        )),
      ));
      await tester.pump();
      await tester.pumpAndSettle();
      expect(find.byKey(const Key("signin-shatter-overlay")), findsOneWidget);
    });
  });
}

class _AlwaysClientSignedIn extends ClientSignedIn {
  @override
  bool build() => true;
}

class _OwnerSignedIn extends TrainerAuthNotifier {
  @override
  String? build() => "owner";
}
