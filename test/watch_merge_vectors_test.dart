import "dart:io";

import "package:flutter_test/flutter_test.dart";
import "package:onefitness/core/watch/watch_log_merge.dart";

void main() {
  test("shared merge vectors match the phone merger", () {
    final raw = File("test/watch_merge_vectors.json").readAsStringSync();
    final root = decodeMergeVectors(raw);
    final cases = (root["cases"] as List).cast<Map<String, dynamic>>();
    expect(cases, isNotEmpty);
    for (final item in cases) {
      final older = loggedSetFromVector(Map<String, dynamic>.from(item["older"] as Map));
      final newer = loggedSetFromVector(Map<String, dynamic>.from(item["newer"] as Map));
      final merged = mergeLoggedSet(older, newer);
      final expectMap = Map<String, dynamic>.from(item["expect"] as Map);
      if (expectMap.containsKey("completedReps")) {
        expect(merged.completedReps, expectMap["completedReps"], reason: item["name"] as String);
      }
      if (expectMap.containsKey("completedWeight")) {
        expect(merged.completedWeight, expectMap["completedWeight"], reason: item["name"] as String);
      }
      if (expectMap.containsKey("firstSideReps")) {
        expect(merged.firstSideReps, expectMap["firstSideReps"], reason: item["name"] as String);
      }
      if (expectMap.containsKey("otherSideReps")) {
        expect(merged.otherSideReps, expectMap["otherSideReps"], reason: item["name"] as String);
      }
      if (expectMap.containsKey("firstSideWeight")) {
        expect(merged.firstSideWeight, expectMap["firstSideWeight"], reason: item["name"] as String);
      }
      if (expectMap.containsKey("otherSideWeight")) {
        expect(merged.otherSideWeight, expectMap["otherSideWeight"], reason: item["name"] as String);
      }
      if (expectMap.containsKey("firstSideTime")) {
        expect(merged.firstSideTime, expectMap["firstSideTime"], reason: item["name"] as String);
      }
      if (expectMap.containsKey("otherSideTime")) {
        expect(merged.otherSideTime, expectMap["otherSideTime"], reason: item["name"] as String);
      }
      if (expectMap.containsKey("repsAt")) {
        expect(merged.repsAt, expectMap["repsAt"], reason: item["name"] as String);
      }
      if (expectMap.containsKey("clearedFields")) {
        expect(
          merged.clearedFields.toSet(),
          (expectMap["clearedFields"] as List).map((e) => e.toString()).toSet(),
          reason: item["name"] as String,
        );
      }
    }
  });
}
