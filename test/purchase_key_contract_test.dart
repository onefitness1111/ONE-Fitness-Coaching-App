import "dart:convert";
import "dart:io";

import "package:flutter_test/flutter_test.dart";
import "package:onefitness/core/utils/membership_entries.dart";
import "package:onefitness/data/models/client_plan.dart";

/// Writes the exact purchase keys the app produces. The SQL contract test
/// feeds these strings into package_entry_match_key and the remaining-sessions save.
void main() {
  test("app purchase keys are the canonical form", () {
    final cases = <Map<String, Object?>>[
      {
        "name": "legacy-payment",
        "index": 0,
        "entry": {
          "planId": "pkg-8",
          "status": "active",
          "startDate": "2026-12-01",
          "paymentIntentId": "pi_123",
          "primary": true,
          "maxSessionsOverride": 8,
        },
      },
      {
        "name": "legacy-no-payment",
        "index": 0,
        "entry": {
          "planId": "pkg-8",
          "status": "active",
          "startDate": "2026-12-01",
          "primary": true,
          "maxSessionsOverride": 8,
        },
      },
      {
        "name": "legacy-no-start",
        "index": 0,
        "entry": {
          "planId": "pkg-8",
          "status": "active",
          "startDate": "",
          "paymentIntentId": "pi_nostart",
          "primary": true,
          "maxSessionsOverride": 8,
        },
      },
      {
        "name": "entry-id",
        "index": 0,
        "entry": {
          "planId": "pkg-8",
          "status": "active",
          "startDate": "2026-12-01",
          "entryId": "purchase-1",
          "paymentIntentId": "pi_999",
          "primary": true,
          "maxSessionsOverride": 8,
        },
      },
    ];

    final out = <Map<String, Object?>>[];
    for (final row in cases) {
      final raw = Map<String, dynamic>.from(row["entry"]! as Map);
      final entry = ClientPlanEnrollment(
        planId: raw["planId"] as String,
        status: raw["status"] as String,
        startDate: raw["startDate"] as String,
        entryId: raw["entryId"] as String?,
        primary: raw["primary"] == true,
        paymentIntentId: raw["paymentIntentId"] as String?,
        maxSessionsOverride: raw["maxSessionsOverride"] as int?,
      );
      final key = membershipEntryKey(entry, row["index"]! as int);
      expect(key.contains("pi_"), isFalse, reason: row["name"] as String);
      out.add({
        "name": row["name"],
        "index": row["index"],
        "key": key,
        "entry": raw,
      });
    }

    expect(out[0]["key"], "legacy:pkg-8:2026-12-01:0");
    expect(out[1]["key"], "legacy:pkg-8:2026-12-01:0");
    expect(out[2]["key"], "legacy:pkg-8::0");
    expect(out[3]["key"], "purchase-1");

    final path = Platform.environment["PURCHASE_KEY_FILE"] ?? "/tmp/one_purchase_keys.json";
    File(path).writeAsStringSync(out.map(jsonEncode).join("\n"));
  });
}
