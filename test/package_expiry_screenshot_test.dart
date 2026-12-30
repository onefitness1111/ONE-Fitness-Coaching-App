import "dart:io";
import "dart:ui" as ui;

import "package:flutter/material.dart";
import "package:flutter/rendering.dart";
import "package:flutter/services.dart";
import "package:flutter_test/flutter_test.dart";
import "package:onefitness/core/theme/app_colors.dart";
import "package:onefitness/core/theme/app_theme.dart";
import "package:onefitness/core/utils/package_expiry.dart";
import "package:onefitness/core/widgets/app_card.dart";
import "package:onefitness/core/widgets/package_end_date_line.dart";
import "package:onefitness/core/widgets/package_end_date_picker.dart";
import "package:onefitness/data/models/client_info.dart";
import "package:onefitness/data/models/client_plan.dart";
import "package:onefitness/data/models/membership_plan.dart";
import "package:onefitness/features/trainer/clients/plan_expiry_row.dart";

/// SAMPLE DATA screenshots for package end dates. Not live client data.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets("SAMPLE DATA package end date screenshots", (tester) async {
    await tester.runAsync(_loadFonts);
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    Future<void> shot(String name) async {
      await tester.pump();
      final boundary = tester.renderObject<RenderRepaintBoundary>(find.byKey(const Key("shot")));
      final image = await tester.runAsync(() => boundary.toImage(pixelRatio: 2));
      final bytes = await tester.runAsync(() => image!.toByteData(format: ui.ImageByteFormat.png));
      File("/opt/cursor/artifacts/$name.png")
        ..parent.createSync(recursive: true)
        ..writeAsBytesSync(bytes!.buffer.asUint8List());
    }

    Widget framed({required bool dark, required double scale, required WidgetBuilder builder}) {
      AppColors.apply(dark ? AppPalette.dark : AppPalette.light);
      final base = AppTheme.themeFor(dark ? ThemeMode.dark : ThemeMode.light, dark ? Brightness.dark : Brightness.light);
      return RepaintBoundary(
        key: const Key("shot"),
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: base.copyWith(
            textTheme: base.textTheme.apply(fontFamily: "Montserrat", bodyColor: AppColors.txt, displayColor: AppColors.txt),
            primaryTextTheme: base.primaryTextTheme.apply(fontFamily: "Montserrat"),
          ),
          builder: (context, appChild) => MediaQuery(
            data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)),
            child: DefaultTextStyle.merge(
              style: TextStyle(fontFamily: "Montserrat", decoration: TextDecoration.none, color: AppColors.txt),
              child: appChild ?? const SizedBox.shrink(),
            ),
          ),
          home: Scaffold(
            backgroundColor: dark ? AppPalette.dark.bg : AppPalette.light.bg,
            body: Padding(
              padding: const EdgeInsets.all(18),
              child: Builder(builder: (context) {
                AppColors.apply(dark ? AppPalette.dark : AppPalette.light);
                return builder(context);
              }),
            ),
          ),
        ),
      );
    }

    const info = ClientInfo(
      id: "sample-eric",
      name: "Eric",
      membershipPlanId: "pkg-36",
      plans: [
        ClientPlanEnrollment(
          planId: "pkg-36",
          status: "active",
          startDate: "2026-12-01",
          endsAt: "2027-06-02",
        ),
      ],
    );
    const plan = MembershipPlan(
      id: "pkg-36",
      name: "36 One-on-One Sessions",
      kind: PlanKind.package,
      maxSessions: 36,
      priceCents: 84000,
    );

    Widget sampleBanner(String title) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text("SAMPLE DATA", style: TextStyle(fontSize: 11, color: AppColors.mute, fontWeight: FontWeight.w800, letterSpacing: 0.8)),
          const SizedBox(height: 8),
          Text(title, style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800, color: AppColors.txt)),
          const SizedBox(height: 12),
          const PackageEndDateLine(endsAt: "2027-06-02", sessionsLeft: 36),
          const SizedBox(height: 16),
          PlanExpiryRow(info: info, plan: plan, sessionsLeft: 36, onChanged: (_) {}),
        ],
      );
    }

    await tester.pumpWidget(framed(dark: true, scale: 1, builder: (_) => sampleBanner("Client profile")));
    await shot("sample-profile-end-date-dark");

    await tester.pumpWidget(framed(dark: false, scale: 1, builder: (_) => sampleBanner("Client dashboard")));
    await shot("sample-dashboard-end-date-light");

    await tester.pumpWidget(framed(dark: true, scale: 2, builder: (_) => sampleBanner("Access Hub · large text")));
    await shot("sample-access-hub-end-date-dark-2x");

    await tester.pumpWidget(framed(
      dark: false,
      scale: 2,
      builder: (context) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text("SAMPLE DATA", style: TextStyle(fontSize: 11, color: AppColors.mute, fontWeight: FontWeight.w800, letterSpacing: 0.8)),
          const SizedBox(height: 12),
          TextButton(
            onPressed: () => pickPackageEndDate(context, planName: "36 One-on-One Sessions"),
            child: const Text("Set date"),
          ),
        ],
      ),
    ));
    await tester.tap(find.text("Set date"));
    await tester.pumpAndSettle();
    await shot("sample-end-date-picker-light-2x");
    await tester.tap(find.text("Cancel"));
    await tester.pumpAndSettle();

    await tester.pumpWidget(framed(
      dark: true,
      scale: 1.3,
      builder: (_) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text("SAMPLE DATA", style: TextStyle(fontSize: 11, color: AppColors.mute, fontWeight: FontWeight.w800, letterSpacing: 0.8)),
          const SizedBox(height: 12),
          AppCard(
            borderColor: AppColors.warning,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text("PACKAGE ENDS TODAY", style: TextStyle(fontSize: 12, color: AppColors.warning, fontWeight: FontWeight.w700, letterSpacing: 0.6)),
                const SizedBox(height: 6),
                Text(
                  packageExpiryWarningBody(
                    kind: PackageExpiryWarningKind.dayOf,
                    planName: "36 One-on-One Sessions",
                    endsAt: "2027-06-02",
                    sessionsLeft: 4,
                  ),
                  style: TextStyle(fontSize: 14, height: 1.35, color: AppColors.txt),
                ),
              ],
            ),
          ),
        ],
      ),
    ));
    await shot("sample-day-of-warning-dark");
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
}
