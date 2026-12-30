import "dart:convert";

import "../../data/models/workout_log.dart";

/// Merges two finishes of one watch-shared attempt. Empty placeholders and
/// omitted sets do not erase the other device. A newer stamped edit wins.
WorkoutLogEntry mergeWatchLogs(WorkoutLogEntry older, WorkoutLogEntry newer) {
  final used = <int>{};
  final exercises = <LoggedExercise>[];
  for (var i = 0; i < newer.exercises.length; i++) {
    final incoming = newer.exercises[i];
    var match = -1;
    if (i < older.exercises.length && older.exercises[i].name == incoming.name) {
      match = i;
    } else {
      for (var j = 0; j < older.exercises.length; j++) {
        if (used.contains(j)) continue;
        final prior = older.exercises[j];
        if ((incoming.exerciseId != null && prior.exerciseId == incoming.exerciseId) ||
            prior.name == incoming.name) {
          match = j;
          break;
        }
      }
    }
    if (match < 0) {
      exercises.add(incoming);
      continue;
    }
    used.add(match);
    exercises.add(_mergeExercise(older.exercises[match], incoming));
  }
  for (var j = 0; j < older.exercises.length; j++) {
    if (!used.contains(j)) exercises.add(older.exercises[j]);
  }
  return WorkoutLogEntry(
    id: newer.id,
    date: newer.date,
    programId: newer.programId,
    programName: newer.programName,
    dayId: newer.dayId,
    dayTitle: newer.dayTitle,
    exercises: exercises,
    loggedAt: newer.loggedAt ?? older.loggedAt,
    loggedBy: newer.loggedBy,
    loggedByName: newer.loggedByName ?? older.loggedByName,
    coachComment: newer.coachComment ?? older.coachComment,
    coachCommentAt: newer.coachCommentAt ?? older.coachCommentAt,
    swaps: newer.swaps.isNotEmpty ? newer.swaps : older.swaps,
    durationMin: newer.durationMin ?? older.durationMin,
  );
}

/// Finish-time saves of a watch-shared attempt merge. Later edits replace.
bool shouldMergeWatchFinish(WorkoutLogEntry incoming) => incoming.watchShared;

/// A later edit of a saved log replaces it, even if that log was finished
/// from a watch-shared attempt.
WorkoutLogEntry replaceSavedLog(WorkoutLogEntry edited) => edited;

LoggedExercise _mergeExercise(LoggedExercise older, LoggedExercise newer) {
  final byNum = {for (final set in older.sets) set.setNum: set};
  final sets = <LoggedSet>[];
  final seen = <int>{};
  for (final set in newer.sets) {
    seen.add(set.setNum);
    sets.add(mergeLoggedSet(byNum[set.setNum], set));
  }
  for (final set in older.sets) {
    if (!seen.contains(set.setNum)) sets.add(set);
  }
  sets.sort((a, b) => a.setNum.compareTo(b.setNum));
  final oldRounds = older.roundsCompleted ?? 0;
  final newRounds = newer.roundsCompleted ?? 0;
  return LoggedExercise(
    name: newer.name,
    exerciseId: newer.exerciseId ?? older.exerciseId,
    sets: sets,
    roundsPlanned: newer.roundsPlanned ?? older.roundsPlanned,
    roundsCompleted: (older.roundsCompleted == null && newer.roundsCompleted == null)
        ? null
        : (oldRounds > newRounds ? oldRounds : newRounds),
  );
}

bool _blank(LoggedSet set) =>
    !set.completed &&
    set.completedReps == null &&
    set.completedWeight == null &&
    (set.completedTime ?? "").trim().isEmpty &&
    (set.completedDistance ?? "").trim().isEmpty &&
    set.firstSideReps == null &&
    set.otherSideReps == null;

DateTime? _at(String? raw) => raw == null || raw.isEmpty ? null : DateTime.tryParse(raw)?.toUtc();

bool _cleared(LoggedSet set, String field) => set.clearedFields.contains(field);

DateTime? _fieldAt(LoggedSet set, String? stamp) => _at(stamp) ?? _at(set.setLoggedAt);

bool _strictlyNewer(DateTime? incoming, DateTime? stored) =>
    incoming != null && stored != null && incoming.isAfter(stored);

bool _newerOrEqual(DateTime? incoming, DateTime? stored) =>
    incoming == null || stored == null || !incoming.isBefore(stored);

class _Picked<T> {
  const _Picked(this.value, this.stamp, this.cleared);
  final T? value;
  final String? stamp;
  final bool cleared;
}

/// Shared merge used by the phone logger and the vector tests.
LoggedSet mergeLoggedSet(LoggedSet? older, LoggedSet newer) {
  if (older == null) return newer;
  if (_blank(newer) && _at(newer.setLoggedAt) == null && newer.clearedFields.isEmpty) return older;

  _Picked<T> pick<T>(String field, T? oldValue, T? newValue, String? oldStamp, String? newStamp, {required bool text}) {
    final oldCleared = _cleared(older, field);
    final newCleared = _cleared(newer, field);
    final oldAt = _fieldAt(older, oldStamp);
    final newAt = _fieldAt(newer, newStamp);
    final emptyNew = text ? ((newValue as String?) ?? "").trim().isEmpty : newValue == null;
    final emptyOld = text ? ((oldValue as String?) ?? "").trim().isEmpty : oldValue == null;
    if (newCleared && _newerOrEqual(newAt, oldAt)) {
      return _Picked(null, newStamp ?? newer.setLoggedAt ?? oldStamp, true);
    }
    if (newCleared) {
      return _Picked(emptyOld ? null : oldValue, oldStamp, oldCleared || emptyOld);
    }
    if (emptyNew) {
      return _Picked(emptyOld ? newValue ?? oldValue : oldValue, emptyOld ? (newStamp ?? oldStamp) : oldStamp, oldCleared);
    }
    if (oldCleared && !_strictlyNewer(newAt, oldAt)) {
      return _Picked(null, oldStamp, true);
    }
    if (emptyOld || oldAt == null || newAt == null || !newAt.isBefore(oldAt)) {
      return _Picked(newValue, newStamp ?? oldStamp, false);
    }
    return _Picked(oldValue, oldStamp, false);
  }

  final reps = pick("completedReps", older.completedReps, newer.completedReps, older.repsAt, newer.repsAt, text: false);
  final weight = pick("completedWeight", older.completedWeight, newer.completedWeight, older.weightAt, newer.weightAt, text: false);
  final time = pick("completedTime", older.completedTime, newer.completedTime, older.timeAt, newer.timeAt, text: true);
  final distance = pick("completedDistance", older.completedDistance, newer.completedDistance, older.distanceAt, newer.distanceAt, text: true);
  final firstReps = pick("firstSideReps", older.firstSideReps, newer.firstSideReps, older.firstSideRepsAt, newer.firstSideRepsAt, text: false);
  final otherReps = pick("otherSideReps", older.otherSideReps, newer.otherSideReps, older.otherSideRepsAt, newer.otherSideRepsAt, text: false);
  final firstWeight = pick("firstSideWeight", older.firstSideWeight, newer.firstSideWeight, older.firstSideWeightAt, newer.firstSideWeightAt, text: false);
  final otherWeight = pick("otherSideWeight", older.otherSideWeight, newer.otherSideWeight, older.otherSideWeightAt, newer.otherSideWeightAt, text: false);
  final firstTime = pick("firstSideTime", older.firstSideTime, newer.firstSideTime, older.firstSideTimeAt, newer.firstSideTimeAt, text: true);
  final otherTime = pick("otherSideTime", older.otherSideTime, newer.otherSideTime, older.otherSideTimeAt, newer.otherSideTimeAt, text: true);

  final cleared = <String>[
    if (reps.cleared) "completedReps",
    if (weight.cleared) "completedWeight",
    if (time.cleared) "completedTime",
    if (distance.cleared) "completedDistance",
    if (firstReps.cleared) "firstSideReps",
    if (otherReps.cleared) "otherSideReps",
    if (firstWeight.cleared) "firstSideWeight",
    if (otherWeight.cleared) "otherSideWeight",
    if (firstTime.cleared) "firstSideTime",
    if (otherTime.cleared) "otherSideTime",
  ];

  return LoggedSet(
    setNum: newer.setNum,
    targetReps: newer.targetReps,
    completedReps: reps.value,
    completedWeight: weight.value,
    completedTime: time.value,
    completedDistance: distance.value,
    completed: reps.value != null || weight.value != null || (time.value ?? "").trim().isNotEmpty || (distance.value ?? "").trim().isNotEmpty,
    setLoggedAt: newer.setLoggedAt ?? older.setLoggedAt,
    firstSideReps: firstReps.value,
    otherSideReps: otherReps.value,
    firstSideWeight: firstWeight.value,
    otherSideWeight: otherWeight.value,
    firstSideTime: firstTime.value,
    otherSideTime: otherTime.value,
    repsAt: reps.stamp,
    weightAt: weight.stamp,
    timeAt: time.stamp,
    distanceAt: distance.stamp,
    firstSideRepsAt: firstReps.stamp,
    otherSideRepsAt: otherReps.stamp,
    firstSideWeightAt: firstWeight.stamp,
    otherSideWeightAt: otherWeight.stamp,
    firstSideTimeAt: firstTime.stamp,
    otherSideTimeAt: otherTime.stamp,
    clearedFields: cleared,
  );
}

LoggedSet loggedSetFromVector(Map<String, dynamic> raw) => LoggedSet(
      setNum: (raw["setNum"] as num?)?.toInt() ?? 0,
      targetReps: (raw["targetReps"] as num?)?.toInt() ?? 0,
      completedReps: (raw["completedReps"] as num?)?.toInt(),
      completedWeight: (raw["completedWeight"] as num?)?.toDouble(),
      completedTime: raw["completedTime"] as String?,
      completedDistance: raw["completedDistance"] as String?,
      completed: raw["completed"] as bool? ?? false,
      setLoggedAt: raw["setLoggedAt"] as String?,
      firstSideReps: (raw["firstSideReps"] as num?)?.toInt(),
      otherSideReps: (raw["otherSideReps"] as num?)?.toInt(),
      firstSideWeight: (raw["firstSideWeight"] as num?)?.toDouble(),
      otherSideWeight: (raw["otherSideWeight"] as num?)?.toDouble(),
      firstSideTime: raw["firstSideTime"] as String?,
      otherSideTime: raw["otherSideTime"] as String?,
      repsAt: raw["repsAt"] as String?,
      weightAt: raw["weightAt"] as String?,
      timeAt: raw["timeAt"] as String?,
      distanceAt: raw["distanceAt"] as String?,
      firstSideRepsAt: raw["firstSideRepsAt"] as String?,
      otherSideRepsAt: raw["otherSideRepsAt"] as String?,
      firstSideWeightAt: raw["firstSideWeightAt"] as String?,
      otherSideWeightAt: raw["otherSideWeightAt"] as String?,
      firstSideTimeAt: raw["firstSideTimeAt"] as String?,
      otherSideTimeAt: raw["otherSideTimeAt"] as String?,
      clearedFields: (raw["clearedFields"] as List?)?.map((e) => e.toString()).toList() ?? const [],
    );

Map<String, dynamic> decodeMergeVectors(String source) =>
    jsonDecode(source) as Map<String, dynamic>;

/// Watch finish must not replace a confirmed watch log with a partial phone log.
WorkoutLogEntry watchFinishEntry({
  required WorkoutLogEntry phone,
  required WorkoutLogEntry? existing,
}) {
  if (existing == null) return phone;
  return mergeWatchLogs(existing, phone);
}
