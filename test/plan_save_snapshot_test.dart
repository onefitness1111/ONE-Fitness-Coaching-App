import "package:flutter_test/flutter_test.dart";
import "package:onefitness/core/supabase/supabase_service.dart";
import "package:onefitness/core/utils/plan_snapshot.dart";
import "package:onefitness/data/models/client_info.dart";
import "package:onefitness/data/models/client_plan.dart";

/// Live rows store modeled defaults the serializer omits, plus keys the
/// app does not model. The expected snapshot has to be that stored JSON.
const _realistic = [
  {
    "planId": "mem",
    "status": "active",
    "startDate": "2026-11-01",
    "entryId": "mem-1",
    "primary": false,
    "termMonths": null,
    "rolloverSessions": 0,
    "endedAt": "2026-10-01",
    "expiredAt": "2026-10-02",
  },
  {
    "planId": "pack",
    "status": "active",
    "startDate": "2026-12-01",
    "entryId": "pack-1",
    "primary": true,
    "termMonths": null,
    "rolloverSessions": 0,
  },
];

List<ClientPlanEnrollment> _load(List<dynamic> raw) => SupabaseService.enrollmentsFromJson(raw);

void main() {
  test("load keeps the server snapshot, including null, false, and zero", () {
    final loaded = _load(_realistic);
    final snapshot = originalPlansSnapshot(expected: loaded);
    expect(samePlansJson(_realistic, snapshot), isTrue);
    expect(samePlansJson(_realistic, [for (final entry in loaded) entry.toJson()]), isFalse);
    expect(loaded.first.sourceJson!["termMonths"], isNull);
    expect(loaded.first.sourceJson!["rolloverSessions"], 0);
    expect(loaded.first.sourceJson!["primary"], false);
    expect(loaded.first.sourceJson!["endedAt"], "2026-10-01");
    expect(loaded.first.sourceJson!["expiredAt"], "2026-10-02");
  });

  test("load, save, save again, and conflict then retry use the stored JSON", () {
    var server = [for (final row in _realistic) Map<String, dynamic>.from(row)];
    var screen = _load(server);

    // First save: expiry on the loaded purchase.
    final firstNext = [
      for (final entry in screen)
        if (entry.entryId == "pack-1") entry.copyWith(endsAt: "2027-01-15") else entry,
    ];
    expect(samePlansJson(server, originalPlansSnapshot(expected: screen)), isTrue);
    // The write keeps the loaded keys, and the trigger may rewrite primary.
    server = [
      for (final entry in firstNext)
        {
          ...Map<String, dynamic>.from(entry.sourceJson ?? const {}),
          ...entry.toJson(),
          if (entry.entryId == "pack-1") "endsAt": "2027-01-15",
          if (entry.entryId == "pack-1") "primary": true,
          if (entry.entryId == "mem-1") "primary": false,
        },
    ];
    screen = _load(server);
    expect(samePlansJson(server, originalPlansSnapshot(expected: screen)), isTrue);
    expect(screen.every((entry) => entry.sourceJson != null), isTrue);

    // Second save starts from the reloaded snapshot, including a new entry.
    final added = ClientPlanEnrollment(
      planId: "pack",
      status: "active",
      startDate: "2026-12-30",
      entryId: "pack-2",
    );
    final secondNext = [...screen, added];
    expect(samePlansJson(server, originalPlansSnapshot(expected: screen)), isTrue);
    server = [for (final entry in secondNext) entry.toJson()];
    screen = _load(server);
    expect(screen.last.sourceJson!["entryId"], "pack-2");
    expect(samePlansJson(server, originalPlansSnapshot(expected: screen)), isTrue);

    // A concurrent write makes the kept snapshot stale.
    final stale = screen;
    server = [
      for (final row in server)
        {
          ...Map<String, dynamic>.from(row as Map),
          if (row["entryId"] == "pack-1") "priceCents": 1200,
        },
    ];
    expect(samePlansJson(server, originalPlansSnapshot(expected: stale)), isFalse);

    // Retry after reload uses the JSON the server now holds.
    screen = _load(server);
    expect(samePlansJson(server, originalPlansSnapshot(expected: screen)), isTrue);
    final retry = [
      for (final entry in screen)
        if (entry.entryId == "pack-2") entry.copyWith(endsAt: "2027-02-01") else entry,
    ];
    server = [for (final entry in retry) entry.toJson()];
    screen = _load(server);
    expect(samePlansJson(server, originalPlansSnapshot(expected: screen)), isTrue);
    expect(screen.last.endsAt, "2027-02-01");
  });

  test("a screen that keeps reloaded plans also keeps the stored JSON", () {
    final loaded = _load(_realistic);
    final info = ClientInfo(id: "c1", name: "Pat", plans: loaded, plansJson: _realistic);
    final kept = info.copyWith(plans: loaded);
    expect(samePlansJson(_realistic, kept.plansJson), isTrue);
    expect(samePlansJson(_realistic, originalPlansSnapshot(expected: kept.plans, expectedJson: kept.plansJson)), isTrue);
  });
}
