import "dart:io";
import "dart:ui" as ui;

import "package:flutter/material.dart";
import "package:flutter/rendering.dart";
import "package:flutter/services.dart";
import "package:flutter_test/flutter_test.dart";
import "package:onefitness/core/theme/app_colors.dart";
import "package:onefitness/core/theme/app_theme.dart";
import "package:onefitness/core/widgets/success_ripple.dart";

Future<void> _loadFonts() async {
  final loader = FontLoader("Montserrat");
  for (final name in [
    "Montserrat-Regular.ttf",
    "Montserrat-Medium.ttf",
    "Montserrat-SemiBold.ttf",
    "Montserrat-Bold.ttf",
  ]) {
    final bytes = await File("assets/fonts/$name").readAsBytes();
    loader.addFont(Future<ByteData>.value(ByteData.sublistView(bytes)));
  }
  await loader.load();
}

const _shotKey = Key("ripple-shot");

Future<void> _save(WidgetTester tester, String name) async {
  final boundary =
      tester.renderObject(find.byKey(_shotKey)) as RenderRepaintBoundary;
  final image = await tester.runAsync(() => boundary.toImage(pixelRatio: 2));
  final bytes = await tester.runAsync(
    () => image!.toByteData(format: ui.ImageByteFormat.png),
  );
  final dir = Directory("/tmp/ripple-shots");
  dir.createSync(recursive: true);
  File("${dir.path}/$name").writeAsBytesSync(bytes!.buffer.asUint8List());
}

Widget _frame({
  required SuccessRippleEvent event,
  required bool held,
  required bool light,
  String? subtitle,
  List<SuccessRippleDetail> details = const [],
}) {
  AppColors.apply(light ? AppPalette.light : AppPalette.dark);
  final base = AppTheme.themeFor(
    light ? ThemeMode.light : ThemeMode.dark,
    light ? Brightness.light : Brightness.dark,
  );
  return MaterialApp(
    theme: base.copyWith(
      textTheme: base.textTheme.apply(fontFamily: "Montserrat"),
      primaryTextTheme: base.primaryTextTheme.apply(fontFamily: "Montserrat"),
    ),
    home: RepaintBoundary(
      key: _shotKey,
      child: ColoredBox(
        color: light ? AppPalette.light.bg : AppPalette.dark.bg,
        child: SuccessRippleOverlay(
        event: event,
        held: held,
        subtitle: subtitle,
        details: details,
        onDismiss: () {},
        ),
      ),
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(_loadFonts);
  tearDown(() => AppColors.apply(AppPalette.dark));

  testWidgets("purchase end state", (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      _frame(
        event: SuccessRippleEvent.purchase,
        held: true,
        light: false,
        subtitle: "8 Semi-Private Sessions",
        details: const [
          SuccessRippleDetail("Package", "8 Semi-Private Sessions"),
          SuccessRippleDetail("Client", "Sample Client"),
          SuccessRippleDetail("Total", "\$400"),
        ],
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 1800));
    expect(find.text("Purchase complete"), findsOneWidget);
    expect(find.text("Done"), findsOneWidget);
    await _save(tester, "ripple-purchase.png");
  });

  testWidgets("booking end state", (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      _frame(
        event: SuccessRippleEvent.booking,
        held: true,
        light: true,
        subtitle: "Mon, Jan 4 at 9:00 AM",
        details: const [
          SuccessRippleDetail("Coach", "Coach Chris"),
          SuccessRippleDetail("Place", "Sample Studio"),
        ],
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 1800));
    expect(find.text("Session booked"), findsOneWidget);
    expect(find.text("Done"), findsOneWidget);
    await _save(tester, "ripple-booking.png");
  });

  testWidgets("purchase mid-ripple", (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      _frame(
        event: SuccessRippleEvent.purchase,
        held: true,
        light: false,
        subtitle: "8 Semi-Private Sessions",
        details: const [
          SuccessRippleDetail("Package", "8 Semi-Private Sessions"),
          SuccessRippleDetail("Client", "Sample Client"),
          SuccessRippleDetail("Total", "\$400"),
        ],
      ),
    );
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 260));
    await _save(tester, "ripple-mid.png");
  });

  testWidgets("workout end state", (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      _frame(
        event: SuccessRippleEvent.workout,
        held: false,
        light: false,
        subtitle: "Sample Client · Push Day",
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 920));
    expect(find.text("Workout logged"), findsOneWidget);
    expect(find.text("Saving workout"), findsNothing);
    await _save(tester, "ripple-workout.png");
  });

  testWidgets("nutrition end state", (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      _frame(
        event: SuccessRippleEvent.nutrition,
        held: false,
        light: true,
        subtitle: "Sample Client · Chicken bowl",
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 920));
    expect(find.text("Meal logged"), findsOneWidget);
    expect(find.text("Saving meal"), findsNothing);
    await _save(tester, "ripple-nutrition.png");
  });
}
