import "dart:io";
import "dart:ui" as ui;

import "package:flutter/material.dart";
import "package:flutter/rendering.dart";
import "package:flutter/services.dart";
import "package:flutter_riverpod/flutter_riverpod.dart";
import "package:flutter_test/flutter_test.dart";
import "package:onefitness/core/theme/app_colors.dart";
import "package:onefitness/core/theme/app_theme.dart";
import "package:onefitness/data/models/client_info.dart";
import "package:onefitness/data/models/client_plan.dart";
import "package:onefitness/data/models/membership_plan.dart";
import "package:onefitness/data/providers/client_providers.dart";
import "package:onefitness/features/client/dashboard/sessions_remaining_badge.dart";
import "package:shared_preferences/shared_preferences.dart";

/// Phone screenshot of the dashboard expired-package card with the dismiss X.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets("dashboard expired card with dismiss X, dark phone", (tester) async {
    SharedPreferences.setMockInitialValues({});
    await tester.runAsync(_loadFonts);
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    AppColors.apply(AppPalette.dark);
    final container = ProviderContainer();
    addTearDown(container.dispose);
    container.read(membershipPlansProvider.notifier).setAll(const [
      MembershipPlan(
        id: "pkg-8",
        name: "8 Semi-Private Package",
        kind: PlanKind.package,
        maxSessions: 8,
        priceCents: 36000,
        allowedTypes: ["semi-private"],
      ),
    ]);

    const info = ClientInfo(
      id: "client-1",
      name: "Alex",
      membershipPlanId: "pkg-8",
      plans: [
        ClientPlanEnrollment(
          planId: "pkg-8",
          status: "expired",
          startDate: "2026-11-19",
          endsAt: "2026-12-19",
          entryId: "enroll-8",
          sessionsRemainingAtExpiry: 7,
        ),
      ],
    );

    final theme = AppTheme.themeFor(ThemeMode.dark, Brightness.dark);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: RepaintBoundary(
          key: const Key("shot"),
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: theme.copyWith(
              textTheme: theme.textTheme.apply(
                fontFamily: "Montserrat",
                bodyColor: AppColors.txt,
                displayColor: AppColors.txt,
              ),
            ),
            home: Scaffold(
              backgroundColor: AppPalette.dark.bg,
              body: SafeArea(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(18, 20, 18, 18),
                  child: DefaultTextStyle.merge(
                    style: TextStyle(
                      fontFamily: "Montserrat",
                      decoration: TextDecoration.none,
                      color: AppColors.txt,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text(
                          "Hey Alex, it's a rest day",
                          style: TextStyle(
                            fontSize: 22,
                            fontWeight: FontWeight.w800,
                            color: AppColors.txt,
                          ),
                        ),
                        const SizedBox(height: 8),
                        Text(
                          "Thursday, December 31",
                          style: TextStyle(fontSize: 13, color: AppColors.mute),
                        ),
                        const SizedBox(height: 20),
                        SessionsRemainingBadge(
                          info: info,
                          bookings: const [],
                          onBuyPackage: () {},
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.byTooltip("Dismiss"), findsOneWidget);
    expect(find.textContaining("expired on December 19, 2026"), findsOneWidget);

    final boundary = tester.renderObject<RenderRepaintBoundary>(find.byKey(const Key("shot")));
    final image = await tester.runAsync(() => boundary.toImage(pixelRatio: 2));
    final bytes = await tester.runAsync(() => image!.toByteData(format: ui.ImageByteFormat.png));
    File("/opt/cursor/artifacts/expired-dismiss.png")
      ..parent.createSync(recursive: true)
      ..writeAsBytesSync(bytes!.buffer.asUint8List());
  });
}

Future<void> _loadFonts() async {
  Future<void> loadFamily(String family, List<String> paths) async {
    final loader = FontLoader(family);
    var added = 0;
    for (final path in paths) {
      try {
        loader.addFont(Future.value(ByteData.sublistView(File(path).readAsBytesSync())));
        added++;
      } catch (_) {}
    }
    if (added > 0) await loader.load();
  }

  await loadFamily("Montserrat", const [
    "assets/fonts/Montserrat-Regular.ttf",
    "assets/fonts/Montserrat-Medium.ttf",
    "assets/fonts/Montserrat-SemiBold.ttf",
    "assets/fonts/Montserrat-Bold.ttf",
  ]);

  final lucide = <String>[
    "packages/lucide_flutter/assets/lucide.ttf",
    "/home/ubuntu/.pub-cache/hosted/pub.dev/lucide_flutter-1.25.0/assets/lucide.ttf",
  ];
  await loadFamily("LucideIcons", lucide);
  await loadFamily("packages/lucide_flutter/LucideIcons", lucide);
}
