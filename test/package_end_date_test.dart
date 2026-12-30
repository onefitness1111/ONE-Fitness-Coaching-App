import "package:flutter/material.dart";
import "package:flutter_test/flutter_test.dart";
import "package:onefitness/core/theme/app_colors.dart";
import "package:onefitness/core/theme/app_theme.dart";
import "package:onefitness/core/utils/package_expiry.dart";
import "package:onefitness/core/widgets/package_end_date_line.dart";
import "package:onefitness/core/widgets/package_end_date_picker.dart";
import "package:onefitness/data/models/client_info.dart";
import "package:onefitness/data/models/client_plan.dart";
import "package:onefitness/data/models/membership_plan.dart";
import "package:onefitness/features/trainer/clients/plan_expiry_row.dart";

const _package = MembershipPlan(
  id: "pkg-36",
  name: "36 One-on-One Sessions",
  kind: PlanKind.package,
  maxSessions: 36,
  priceCents: 84000,
  allowedTypes: ["one-on-one"],
);

ClientInfo _info({String? endsAt}) => ClientInfo(
      id: "client-1",
      name: "Sample Client",
      membershipPlanId: "pkg-36",
      plans: [
        ClientPlanEnrollment(
          planId: "pkg-36",
          status: "active",
          startDate: "2026-12-01",
          endsAt: endsAt,
        ),
      ],
    );

void main() {
  test("the end-date line names the day and the sessions left", () {
    expect(
      packageEndsLine(endsAt: "2027-06-02", sessionsLeft: 36),
      "Ends Jun 2, 2027 · 36 sessions left",
    );
    expect(
      packageEndsLine(endsAt: "2027-06-02", sessionsLeft: 1),
      "Ends Jun 2, 2027 · 1 session left",
    );
  });

  test("the picker opens on a saved date, otherwise today, never today plus 30", () {
    final now = DateTime.utc(2026, 12, 30, 20);
    expect(
      packageEndPickerInitialDate(currentEndsAt: "2027-06-02", now: now),
      DateTime(2027, 6, 2),
    );
    final today = packageEndPickerInitialDate(now: now);
    expect(today, DateTime(2026, 12, 30));
    expect(today, isNot(DateTime(2026, 12, 30).add(const Duration(days: 30))));
  });

  test("warnings fire at 7 days, 1 day, and the last usable day", () {
    expect(
      packageExpiryWarningKind(today: "2027-05-26", endsAt: "2027-06-02", sessionsLeft: 36),
      PackageExpiryWarningKind.sevenDay,
    );
    expect(
      packageExpiryWarningKind(today: "2027-06-01", endsAt: "2027-06-02", sessionsLeft: 36),
      PackageExpiryWarningKind.oneDay,
    );
    expect(
      packageExpiryWarningKind(today: "2027-06-02", endsAt: "2027-06-02", sessionsLeft: 36),
      PackageExpiryWarningKind.dayOf,
    );
  });

  test("no warning when there is no end date, 0 sessions, or the package already ended", () {
    expect(packageExpiryWarningKind(today: "2027-05-26", endsAt: null, sessionsLeft: 36), isNull);
    expect(packageExpiryWarningKind(today: "2027-05-26", endsAt: "2027-06-02", sessionsLeft: 0), isNull);
    expect(
      packageExpiryWarningKind(today: "2027-06-03", endsAt: "2027-06-02", sessionsLeft: 36),
      isNull,
    );
    expect(
      packageExpiryWarningKind(
        today: "2027-05-26",
        endsAt: "2027-06-02",
        sessionsLeft: 36,
        status: "expired",
      ),
      isNull,
    );
  });

  test("day-of copy says the package ends today and how many sessions are left", () {
    expect(
      packageExpiryWarningBody(
        kind: PackageExpiryWarningKind.dayOf,
        planName: "36 One-on-One Sessions",
        endsAt: "2027-06-02",
        sessionsLeft: 4,
      ),
      contains("ends today"),
    );
    expect(
      packageExpiryWarningBody(
        kind: PackageExpiryWarningKind.dayOf,
        planName: "36 One-on-One Sessions",
        endsAt: "2027-06-02",
        sessionsLeft: 4,
      ),
      contains("4 sessions left"),
    );
  });

  test("Pacific day boundaries decide today, including just before midnight", () {
    // 07:59 UTC on Dec 3 is still Dec 2 in Pacific Standard Time.
    expect(packageDaysUntilEnd("2026-12-02", "2026-12-09"), 7);
    final beforeMidnight = DateTime.utc(2026, 12, 3, 7, 59);
    expect(packageEndPickerInitialDate(now: beforeMidnight), DateTime(2026, 12, 2));
    final afterMidnight = DateTime.utc(2026, 12, 3, 8, 0);
    expect(packageEndPickerInitialDate(now: afterMidnight), DateTime(2026, 12, 3));
  });

  testWidgets("ACCESS EXPIRES does not save a silent today-plus-30 date", (tester) async {
    var saved = false;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.themeFor(ThemeMode.dark, Brightness.dark),
        home: Scaffold(
          body: PlanExpiryRow(
            info: _info(),
            plan: _package,
            sessionsLeft: 36,
            onChanged: (_) => saved = true,
          ),
        ),
      ),
    );
    expect(find.text("No end date"), findsWidgets);
    expect(find.textContaining("2027-01-29"), findsNothing);
    await tester.tap(find.byKey(const Key("plan-expiry-set-date")));
    await tester.pumpAndSettle();
    expect(find.text("Choose a date"), findsOneWidget);
    expect(find.byKey(const Key("package-end-no-date")), findsOneWidget);
    await tester.tap(find.text("Cancel"));
    await tester.pumpAndSettle();
    expect(saved, isFalse);
    expect(find.text("No end date"), findsWidgets);
  });

  testWidgets("choosing a date still needs a confirm before it can save", (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.themeFor(ThemeMode.light, Brightness.light),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => pickPackageEndDate(context, planName: "36 One-on-One Sessions"),
              child: const Text("Open"),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text("Open"));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key("package-end-choose-date")));
    await tester.pumpAndSettle();
    expect(find.text("Use this date"), findsOneWidget);
    await tester.tap(find.text("Use this date"));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key("package-end-confirm")), findsOneWidget);
    await tester.tap(find.byKey(const Key("package-end-confirm-cancel")));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key("package-end-confirm")), findsNothing);
  });

  testWidgets("the end-date line stays readable in light and dark at large text", (tester) async {
    for (final dark in [true, false]) {
      AppColors.apply(dark ? AppPalette.dark : AppPalette.light);
      tester.platformDispatcher.textScaleFactorTestValue = 2.0;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.themeFor(dark ? ThemeMode.dark : ThemeMode.light, dark ? Brightness.dark : Brightness.light),
          home: const Scaffold(
            body: PackageEndDateLine(endsAt: "2027-06-02", sessionsLeft: 36),
          ),
        ),
      );
      expect(find.text("Ends Jun 2, 2027 · 36 sessions left"), findsOneWidget);
      expect(tester.takeException(), isNull);
    }
  });
}
