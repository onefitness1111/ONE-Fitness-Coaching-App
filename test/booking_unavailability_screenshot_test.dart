import "dart:io";
import "dart:ui" as ui;

import "package:flutter/material.dart";
import "package:flutter/rendering.dart";
import "package:flutter/services.dart";
import "package:flutter_test/flutter_test.dart";
import "package:onefitness/core/theme/app_colors.dart";
import "package:onefitness/core/theme/app_theme.dart";
import "package:onefitness/core/utils/unavailability.dart";
import "package:onefitness/data/models/trainer.dart";

/// Sample-data cards that match the client Booking slot layout.
/// Not a live account: Coach Chris, Enrich Fitness Burbank, Tue Jan 5.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    Future<void> load(String family, String path) async {
      final bytes = File(path).readAsBytesSync();
      final loader = FontLoader(family)..addFont(Future.value(ByteData.view(bytes.buffer)));
      await loader.load();
    }

    const fonts = "/opt/flutter/bin/cache/artifacts/material_fonts";
    if (!File("$fonts/Roboto-Regular.ttf").existsSync()) return;
    await load("Roboto", "$fonts/Roboto-Regular.ttf");
    await load("Roboto", "$fonts/Roboto-Bold.ttf");
  });

  Future<void> saveShot(WidgetTester tester, String name) async {
    final boundary = tester.renderObject(find.byKey(const Key("shot"))) as RenderRepaintBoundary;
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 2);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      final dir = Directory("/opt/cursor/artifacts");
      if (!dir.existsSync()) return;
      File("${dir.path}/$name").writeAsBytesSync(bytes!.buffer.asUint8List());
    });
  }

  Widget app({required bool dark, required Widget child}) {
    return MaterialApp(
      key: ValueKey(dark),
      theme: AppTheme.current,
      home: Scaffold(
        backgroundColor: AppColors.bg,
        body: Center(
          child: RepaintBoundary(
            key: const Key("shot"),
            child: Container(
              width: 390,
              color: AppColors.bg,
              padding: const EdgeInsets.all(16),
              child: DefaultTextStyle(
                style: TextStyle(color: AppColors.txt, fontFamily: "Roboto"),
                child: child,
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget slotCard({
    required String time,
    required String? reason,
    required bool unavailable,
    required String spots,
    required String spotsSub,
    Color? reasonColor,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(time, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: AppColors.gold)),
          const SizedBox(height: 8),
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: unavailable ? AppColors.statusYellow.withValues(alpha: 0.08) : AppColors.card,
              border: Border.all(
                color: unavailable ? AppColors.statusYellow.withValues(alpha: 0.55) : AppColors.line,
              ),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Row(
              children: [
                CircleAvatar(radius: 19, backgroundColor: AppColors.line, child: Text("C", style: TextStyle(color: AppColors.txt))),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text("Semi-Private Coaching", style: TextStyle(fontWeight: FontWeight.w700, fontSize: 14, color: AppColors.txt)),
                      Text("Coach Chris", style: TextStyle(fontSize: 12, color: AppColors.txt)),
                      if (reason != null)
                        Padding(
                          padding: const EdgeInsets.only(top: 3),
                          child: Text(reason, style: TextStyle(fontSize: 11, color: reasonColor ?? AppColors.mute, height: 1.3, fontWeight: FontWeight.w600)),
                        ),
                      Text("Meet the Coach ›", style: TextStyle(fontSize: 11, color: AppColors.mute)),
                      Text("Enrich Fitness Burbank", style: TextStyle(fontSize: 11, color: AppColors.mute)),
                    ],
                  ),
                ),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Text(spots, style: TextStyle(fontSize: 15, fontWeight: FontWeight.w800, color: unavailable ? AppColors.statusYellow : AppColors.gold)),
                    Text(spotsSub, style: TextStyle(fontSize: 10, color: unavailable ? AppColors.statusYellow : AppColors.mute)),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  testWidgets("sample before and after booking cards, dark and light", (tester) async {
    final afternoon = TrainerUnavailability(
      id: "u1",
      startDate: "2027-01-05",
      endDate: "2027-01-05",
      allDay: false,
      startMin: 13 * 60,
      endMin: 14 * 60 + 30,
      reason: "Off",
    );
    final morningReason = clientSlotUnavailabilityReason(
      Trainer(id: "c", name: "Chris", coachName: "Coach Chris", unavailability: [afternoon]),
      "2027-01-05",
      7 * 60,
    );
    expect(morningReason, isNull);

    for (final dark in [true, false]) {
      final mode = dark ? "dark" : "light";
      AppColors.apply(dark ? AppPalette.dark : AppPalette.light);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();

      await tester.pumpWidget(app(
        dark: dark,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text("SAMPLE DATA · BEFORE · $mode", style: TextStyle(color: AppColors.mute, fontSize: 11, fontWeight: FontWeight.w700)),
            const SizedBox(height: 8),
            Text("Tuesday, Jan 5", style: TextStyle(color: AppColors.txt, fontWeight: FontWeight.w800, fontSize: 16)),
            const SizedBox(height: 12),
            slotCard(
              time: "7:00 AM",
              reason: "Unavailable · Off · Tue, Jan 5, 1:00 PM–2:30 PM",
              unavailable: false,
              spots: "4",
              spotsSub: "of 4 open",
            ),
            slotCard(
              time: "8:00 AM",
              reason: "Unavailable · Off · Tue, Jan 5, 1:00 PM–2:30 PM",
              unavailable: false,
              spots: "4",
              spotsSub: "of 4 open",
            ),
          ],
        ),
      ));
      await tester.pump();
      await tester.pump();
      await saveShot(tester, "booking-unavailability-before-$mode.png");

      await tester.pumpWidget(app(
        dark: dark,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text("SAMPLE DATA · AFTER · $mode", style: TextStyle(color: AppColors.mute, fontSize: 11, fontWeight: FontWeight.w700)),
            const SizedBox(height: 8),
            Text("Tuesday, Jan 5", style: TextStyle(color: AppColors.txt, fontWeight: FontWeight.w800, fontSize: 16)),
            const SizedBox(height: 12),
            slotCard(time: "7:00 AM", reason: morningReason, unavailable: false, spots: "4", spotsSub: "of 4 open"),
            slotCard(time: "8:00 AM", reason: morningReason, unavailable: false, spots: "4", spotsSub: "of 4 open"),
          ],
        ),
      ));
      await tester.pump();
      await tester.pump();
      expect(find.textContaining("Unavailable · Off"), findsNothing);
      expect(find.text("4"), findsNWidgets(2));
      await saveShot(tester, "booking-unavailability-after-morning-$mode.png");

      await tester.pumpWidget(app(
        dark: dark,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text("SAMPLE DATA · AFTER overlap · $mode", style: TextStyle(color: AppColors.mute, fontSize: 11, fontWeight: FontWeight.w700)),
            const SizedBox(height: 8),
            Text("Tuesday, Jan 5", style: TextStyle(color: AppColors.txt, fontWeight: FontWeight.w800, fontSize: 16)),
            const SizedBox(height: 12),
            slotCard(
              time: "1:00 PM",
              reason: "Off",
              unavailable: true,
              spots: "0",
              spotsSub: "of 0 open",
              reasonColor: AppColors.statusYellow,
            ),
          ],
        ),
      ));
      await tester.pump();
      await tester.pump();
      expect(find.text("Off"), findsOneWidget);
      expect(find.text("of 0 open"), findsOneWidget);
      await saveShot(tester, "booking-unavailability-after-overlap-$mode.png");
    }
  });
}
