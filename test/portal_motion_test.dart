import "package:flutter/material.dart";
import "package:flutter_test/flutter_test.dart";
import "package:onefitness/core/theme/app_colors.dart";
import "package:onefitness/core/theme/app_theme.dart";
import "package:onefitness/core/web/portal_layout.dart";
import "package:onefitness/core/web/portal_motion.dart";
import "package:onefitness/core/web/portal_sidebar.dart";
import "package:onefitness/core/widgets/kept_tab_stack.dart";
import "package:onefitness/features/client/log_progress/line_chart_painter.dart";

Widget _app(Widget child, {bool reduceMotion = false, bool wide = true}) {
  debugPortalWideOverride = wide;
  return MaterialApp(
    theme: AppTheme.current,
    home: MediaQuery(
      data: MediaQueryData(
        size: const Size(1280, 800),
        disableAnimations: reduceMotion,
      ),
      child: Scaffold(body: child),
    ),
  );
}

void main() {
  setUp(() => AppColors.apply(AppPalette.dark));
  tearDown(() {
    AppColors.apply(AppPalette.dark);
    debugPortalWideOverride = null;
  });

  test("portal focus timing stays inside the 350–500ms band", () {
    expect(portalFocusDuration.inMilliseconds, inInclusiveRange(350, 500));
    expect(portalFocusCurve, Curves.easeOutCubic);
    expect(portalStaggerOffset, inInclusiveRange(8, 12));
  });

  testWidgets("focus paint drops the blur layer once sigma is zero", (tester) async {
    await tester.pumpWidget(
      _app(
        portalFocusPaint(
          opacity: 1,
          sigma: 0,
          child: const Text("Sharp"),
        ),
      ),
    );
    expect(find.text("Sharp"), findsOneWidget);
    expect(find.byType(ImageFiltered), findsNothing);

    await tester.pumpWidget(
      _app(
        portalFocusPaint(
          opacity: 0.4,
          sigma: 8,
          child: const Text("Soft"),
        ),
      ),
    );
    expect(find.byType(ImageFiltered), findsOneWidget);
  });

  testWidgets("desktop section switch blurs in, then unmounts the blur", (tester) async {
    var screen = "dashboard";
    await tester.pumpWidget(
      _app(
        StatefulBuilder(
          builder: (context, setState) => Column(
            children: [
              TextButton(
                onPressed: () => setState(() => screen = "plans"),
                child: const Text("Go plans"),
              ),
              Expanded(
                child: PortalFocusSwitcher(
                  screenKey: screen,
                  child: Text(screen),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    expect(find.byType(ImageFiltered), findsWidgets);

    await tester.tap(find.text("Go plans"));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    expect(find.text("dashboard"), findsOneWidget);
    expect(find.text("plans"), findsOneWidget);
    expect(find.byType(ImageFiltered), findsWidgets);

    await tester.pump(portalFocusDuration);
    await tester.pump();
    expect(find.text("plans"), findsOneWidget);
    expect(find.text("dashboard"), findsNothing);
    expect(find.byType(ImageFiltered), findsNothing);
  });

  testWidgets("reduced motion skips the desktop blur transition", (tester) async {
    var screen = "dashboard";
    await tester.pumpWidget(
      _app(
        StatefulBuilder(
          builder: (context, setState) => Column(
            children: [
              TextButton(
                onPressed: () => setState(() => screen = "chat"),
                child: const Text("Go chat"),
              ),
              Expanded(
                child: PortalFocusSwitcher(
                  screenKey: screen,
                  child: Text(screen),
                ),
              ),
            ],
          ),
        ),
        reduceMotion: true,
      ),
    );
    await tester.tap(find.text("Go chat"));
    await tester.pump();
    expect(find.text("chat"), findsOneWidget);
    expect(find.text("dashboard"), findsNothing);
    expect(find.byType(ImageFiltered), findsNothing);
  });

  testWidgets("sidebar pill glides to the newly selected item", (tester) async {
    var selected = "dashboard";
    await tester.pumpWidget(
      _app(
        StatefulBuilder(
          builder: (context, setState) => PortalSidebar(
            entries: const [
              PortalNavEntry("dashboard", "Dashboard", Icons.home),
              PortalNavEntry("plans", "Plans", Icons.fitness_center),
              PortalNavEntry("chat", "Chat", Icons.chat),
            ],
            selected: selected,
            onSelect: (id) => setState(() => selected = id),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
    expect(find.byKey(const Key("portal-sidebar-pill")), findsOneWidget);
    final start = tester.getTopLeft(find.byKey(const Key("portal-sidebar-pill"))).dy;

    await tester.tap(find.text("Chat"));
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    final mid = tester.getTopLeft(find.byKey(const Key("portal-sidebar-pill"))).dy;
    expect(mid, greaterThan(start));

    await tester.pump(portalSidebarGlide);
    final end = tester.getTopLeft(find.byKey(const Key("portal-sidebar-pill"))).dy;
    final chat = tester.getTopLeft(find.text("Chat")).dy;
    expect(end, greaterThan(mid - 0.5));
    expect((end - chat).abs(), lessThan(24));
  });

  testWidgets("reduced motion snaps the sidebar pill", (tester) async {
    var selected = "dashboard";
    await tester.pumpWidget(
      _app(
        StatefulBuilder(
          builder: (context, setState) => PortalSidebar(
            entries: const [
              PortalNavEntry("dashboard", "Dashboard", Icons.home),
              PortalNavEntry("chat", "Chat", Icons.chat),
            ],
            selected: selected,
            onSelect: (id) => setState(() => selected = id),
          ),
        ),
        reduceMotion: true,
      ),
    );
    await tester.pump();
    await tester.pump();
    await tester.tap(find.text("Chat"));
    await tester.pump();
    await tester.pump();
    final pill = tester.widget<AnimatedPositioned>(
      find.byKey(const Key("portal-sidebar-pill")),
    );
    expect(pill.duration, Duration.zero);
  });

  testWidgets("staggered entrance keeps the child's laid-out size", (tester) async {
    const child = SizedBox(width: 180, height: 64, child: Text("Card"));
    await tester.pumpWidget(_app(const PortalStagger(child: child)));
    final first = tester.getSize(find.byType(SizedBox).first);
    await tester.pump(portalStaggerDuration);
    expect(tester.getSize(find.byType(SizedBox).first), first);
    expect(find.text("Card"), findsOneWidget);
  });

  testWidgets("kept tabs use a focus transition when the portal flag is on", (tester) async {
    var mode = "dashboard";
    await tester.pumpWidget(
      _app(
        StatefulBuilder(
          builder: (context, setState) => Column(
            children: [
              TextButton(
                onPressed: () => setState(() => mode = "plans"),
                child: const Text("Open plans"),
              ),
              Expanded(
                child: KeptTabStack(
                  mode: mode,
                  focusTransition: true,
                  tabIds: const ["dashboard", "plans"],
                  tabBuilder: (id) => Text("$id tab"),
                  other: const SizedBox.expand(),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    await tester.tap(find.text("Open plans"));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    expect(find.text("dashboard tab"), findsOneWidget);
    expect(find.text("plans tab"), findsOneWidget);
    expect(find.byType(ImageFiltered), findsWidgets);
    await tester.pump(portalFocusDuration);
    await tester.pump();
    expect(find.text("plans tab"), findsOneWidget);
    expect(find.byType(ImageFiltered), findsNothing);
  });

  testWidgets("a wide portal meter fills in from zero", (tester) async {
    await tester.pumpWidget(
      _app(
        const SizedBox(
          width: 200,
          child: PortalMeterBar(value: 0.8, minHeight: 8),
        ),
      ),
    );
    await tester.pump();
    final start = tester.widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator));
    expect(start.value, lessThan(0.8));
    await tester.pump(portalMeterDuration);
    final end = tester.widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator));
    expect(end.value, closeTo(0.8, 0.001));
  });

  testWidgets("a phone meter stays at its value with no entry fill", (tester) async {
    await tester.pumpWidget(
      _app(
        const SizedBox(
          width: 200,
          child: PortalMeterBar(value: 0.8, minHeight: 8),
        ),
        wide: false,
      ),
    );
    final bar = tester.widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator));
    expect(bar.value, 0.8);
  });

  testWidgets("a line chart grows from the baseline on a wide portal", (tester) async {
    await tester.pumpWidget(
      _app(
        const SizedBox(
          width: 200,
          height: 80,
          child: PortalLineChart(
            series: [
              ChartSeries(values: [10, 20, 15], color: Colors.white),
            ],
            minY: 10,
            maxY: 20,
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 40));
    LineChartPainter chartPainter() {
      return tester
          .widgetList<CustomPaint>(find.byType(CustomPaint))
          .map((paint) => paint.painter)
          .whereType<LineChartPainter>()
          .single;
    }

    expect(chartPainter().progress, lessThan(1));
    await tester.pump(portalMeterDuration);
    expect(chartPainter().progress, 1);
  });
}
