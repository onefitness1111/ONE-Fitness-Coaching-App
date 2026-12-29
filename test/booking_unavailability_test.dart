import "dart:io";

import "package:flutter_test/flutter_test.dart";
import "package:onefitness/core/utils/booking_limits.dart";
import "package:onefitness/core/utils/booking_utils.dart";
import "package:onefitness/core/utils/unavailability.dart";
import "package:onefitness/data/models/availability_block.dart";
import "package:onefitness/data/models/trainer.dart";

Trainer coach({
  List<TrainerUnavailability> blocks = const [],
  Map<int, List<int>> byDay = const {
    2: [7 * 60, 8 * 60, 10 * 60, 11 * 60],
  },
}) =>
    Trainer(
      id: "coach-1",
      name: "Chris Legal",
      coachName: "Coach Chris",
      availability: [
        AvailabilityBlock(
          sessionType: "semi-private",
          discipline: "personal-training",
          byDay: byDay,
          durationMin: 60,
          locationName: "Enrich Fitness Burbank",
        ),
      ],
      unavailability: blocks,
    );

TrainerUnavailability block({
  String start = "2027-01-05",
  String? end,
  bool? allDay,
  int? startMin,
  int? endMin,
  String? reason,
}) =>
    TrainerUnavailability(
      id: "u1",
      startDate: start,
      endDate: end ?? start,
      allDay: allDay,
      startMin: startMin,
      endMin: endMin,
      reason: reason,
    );

void main() {
  // Sample day from the client screenshot: Tuesday, Jan 5, Coach Chris,
  // Enrich Fitness Burbank, unavailability 1:00 PM–2:30 PM with reason Off.
  const tue = "2027-01-05";

  group("slot labels", () {
    test("afternoon time off does not label the 7:00 AM or 8:00 AM sessions", () {
      final t = coach(blocks: [
        block(allDay: false, startMin: 13 * 60, endMin: 14 * 60 + 30, reason: "Off"),
      ]);
      expect(fallsInUnavailability(t, tue, slot: 7 * 60), isFalse);
      expect(fallsInUnavailability(t, tue, slot: 8 * 60), isFalse);
      expect(clientSlotUnavailabilityReason(t, tue, 7 * 60), isNull);
      expect(clientSlotUnavailabilityReason(t, tue, 8 * 60), isNull);
      expect(clientUnavailabilityLine(t, tue), isNot(contains("7:00")));
      // The old date-level line is what painted the raw dump on those cards.
      expect(clientUnavailabilityLine(t, tue), contains("Off"));
    });

    test("an overlapping session shows the reason, not the raw time dump", () {
      final t = coach(
        byDay: {
          2: [7 * 60, 13 * 60, 14 * 60],
        },
        blocks: [
          block(allDay: false, startMin: 13 * 60, endMin: 14 * 60 + 30, reason: "Off"),
        ],
      );
      expect(clientSlotUnavailabilityReason(t, tue, 13 * 60), "Off");
      expect(clientSlotUnavailabilityReason(t, tue, 14 * 60), "Off");
      expect(clientSlotUnavailabilityReason(t, tue, 7 * 60), isNull);
      expect(clientSlotUnavailabilityReason(t, tue, 13 * 60), isNot(contains("Unavailable ·")));
      expect(clientSlotUnavailabilityReason(t, tue, 13 * 60), isNot(contains("1:00 PM")));
    });

    test("a blank reason falls back to Coach unavailable", () {
      final t = coach(blocks: [block(allDay: true)]);
      expect(clientSlotUnavailabilityReason(t, tue, 7 * 60), kCoachUnavailableDefault);
    });

    test("all-day and multi-day blocks cover every offered session those days", () {
      final t = coach(
        blocks: [block(start: "2027-01-05", end: "2027-01-07", allDay: true, reason: "Vacation")],
      );
      expect(clientSlotUnavailabilityReason(t, "2027-01-05", 7 * 60), "Vacation");
      expect(clientSlotUnavailabilityReason(t, "2027-01-06", 11 * 60), "Vacation");
      expect(clientSlotUnavailabilityReason(t, "2027-01-07", 8 * 60), "Vacation");
      expect(clientSlotUnavailabilityReason(t, "2027-01-08", 8 * 60), isNull);
    });

    test("partial overlap blocks a session that runs into the window", () {
      final u = block(allDay: false, startMin: 13 * 60, endMin: 14 * 60 + 30, reason: "Off");
      // 12:30–1:30 runs into 1:00.
      expect(unavailabilityOverlapsSlot(u, tue, 12 * 60 + 30), isTrue);
      // 12:00–1:00 ends as the block starts.
      expect(unavailabilityOverlapsSlot(u, tue, 12 * 60), isFalse);
      // 2:30 starts as the block ends.
      expect(unavailabilityOverlapsSlot(u, tue, 14 * 60 + 30), isFalse);
    });
  });

  group("what clients see", () {
    test("time off that misses every normal session is hidden from clients", () {
      final t = coach(blocks: [
        block(allDay: false, startMin: 13 * 60, endMin: 14 * 60 + 30, reason: "Off"),
      ]);
      expect(unavailabilityAffectsClientSessions(t, t.unavailability.first), isFalse);
      expect(upcomingClientVisibleUnavailability(t, tue), isEmpty);
    });

    test("time off that removes a normal session stays visible to clients", () {
      final t = coach(blocks: [block(allDay: true, reason: "Vacation")]);
      expect(unavailabilityAffectsClientSessions(t, t.unavailability.first), isTrue);
      expect(upcomingClientVisibleUnavailability(t, tue), hasLength(1));
      expect(clientUnavailabilityText(t.unavailability.first), "Vacation · Tue, Jan 5");
    });
  });

  group("booking stays closed", () {
    test("an overlapping slot is not bookable even when seats would otherwise be open", () {
      final t = coach(
        byDay: {
          2: [13 * 60],
        },
        blocks: [
          block(allDay: false, startMin: 13 * 60, endMin: 14 * 60 + 30, reason: "Off"),
        ],
      );
      expect(fallsInUnavailability(t, tue, slot: 13 * 60, sessionLen: 60), isTrue);
    });

    test("recurring booking skips a date whose chosen time is unavailable", () {
      final t = coach(
        byDay: {
          2: [7 * 60, 13 * 60],
        },
        blocks: [
          block(allDay: false, startMin: 13 * 60, endMin: 14 * 60 + 30, reason: "Off"),
        ],
      );
      String? skipReason(int slot) {
        if (!fallsInUnavailability(t, tue, slot: slot, sessionLen: 60)) return null;
        return clientSlotUnavailabilityReason(t, tue, slot) ?? kCoachUnavailableDefault;
      }

      expect(skipReason(7 * 60), isNull);
      expect(skipReason(13 * 60), "Off");
    });

    test("the server refusal is shown as a coach-unavailable sentence", () {
      expect(
        clientBookingErrorMessage(Exception("This coach is unavailable at that time.")),
        clientUnavailableRefusal,
      );
    });
  });

  group("time zone", () {
    test("overlap uses the gym calendar date and minutes, not a UTC clock", () {
      // 7:00 AM and 1:00 PM are gym wall times on 2027-01-05. A phone in
      // another zone still compares those stored minutes.
      final u = block(allDay: false, startMin: 13 * 60, endMin: 14 * 60 + 30, reason: "Off");
      expect(unavailabilityOverlapsSlot(u, "2027-01-05", 7 * 60), isFalse);
      expect(unavailabilityOverlapsSlot(u, "2027-01-05", 13 * 60), isTrue);
      expect(unavailabilityOverlapsSlot(u, "2027-01-04", 13 * 60), isFalse);
    });
  });

  group("server rules", () {
    test("the migration refuses overlapping bookings and is not applied here", () {
      final sql = File("supabase/migrations/20261229223000_block_unavailable_coach_booking.sql").readAsStringSync();
      expect(sql, contains("Draft only. Do not apply"));
      expect(sql, contains("coach_unavailability_covers"));
      expect(sql, contains("block_unavailable_coach_booking"));
      expect(sql, contains("This coach is unavailable at that time."));
      expect(sql, contains("before insert or update of trainer_id, date, slot_min, duration_min, cancelled_at"));
      expect(sql, contains("America/Los_Angeles"));
      expect(sql.contains("is_owner"), isFalse);
    });
  });
}
