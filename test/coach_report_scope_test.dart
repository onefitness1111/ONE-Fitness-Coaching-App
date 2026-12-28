import "package:flutter_test/flutter_test.dart";
import "package:onefitness/features/trainer/reports/reports_hub_screen.dart";

void main() {
  test("a standard coach cannot open owner-only financial oversight", () {
    expect(reportAvailable("activity", isOwner: false, canSeeRevenue: true), isFalse);
    expect(reportAvailable("profitability", isOwner: false, canSeeRevenue: false), isFalse);
    expect(reportAvailable("projected", isOwner: false, canSeeRevenue: false), isFalse);
    expect(reportAvailable("payroll", isOwner: false, canSeeRevenue: false), isFalse);
  });

  test("a coach with own-revenue permission still does not get the owner activity log", () {
    expect(reportAvailable("payroll", isOwner: false, canSeeRevenue: true), isTrue);
    expect(reportAvailable("activity", isOwner: false, canSeeRevenue: true), isFalse);
    expect(reportAvailable("activity", isOwner: true, canSeeRevenue: true), isTrue);
  });
}
