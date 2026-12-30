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
    sets.add(_mergeSet(byNum[set.setNum], set));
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

bool _newer(DateTime? incoming, DateTime? stored) =>
    incoming != null && (stored == null || !incoming.isBefore(stored));

LoggedSet _mergeSet(LoggedSet? older, LoggedSet newer) {
  if (older == null) return newer;
  if (_blank(newer) && _at(newer.setLoggedAt) == null && newer.clearedFields.isEmpty) return older;

  T? pick<T>(String field, T? oldValue, T? newValue, String? oldStamp, String? newStamp) {
    final oldCleared = _cleared(older, field);
    final newCleared = _cleared(newer, field);
    final oldAt = _fieldAt(older, oldStamp);
    final newAt = _fieldAt(newer, newStamp);
    if (newCleared && _newer(newAt, oldAt)) return null;
    if (oldCleared && !_newer(newAt, oldAt)) return null;
    if (newValue != null && _newer(newAt ?? _at(newer.setLoggedAt), oldAt)) return newValue;
    return oldValue ?? newValue;
  }

  final cleared = <String>{...older.clearedFields, ...newer.clearedFields};
  final reps = pick("completedReps", older.completedReps, newer.completedReps, older.repsAt, newer.repsAt);
  final weight = pick("completedWeight", older.completedWeight, newer.completedWeight, older.weightAt, newer.weightAt);
  final time = pick("completedTime", older.completedTime, newer.completedTime, older.timeAt, newer.timeAt);
  final distance = pick("completedDistance", older.completedDistance, newer.completedDistance, older.distanceAt, newer.distanceAt);
  if (reps != null) cleared.remove("completedReps");
  if (weight != null) cleared.remove("completedWeight");
  if ((time ?? "").trim().isNotEmpty) cleared.remove("completedTime");
  if ((distance ?? "").trim().isNotEmpty) cleared.remove("completedDistance");

  return LoggedSet(
    setNum: newer.setNum,
    targetReps: newer.targetReps,
    completedReps: reps,
    completedWeight: weight,
    completedTime: time,
    completedDistance: distance,
    completed: reps != null || weight != null || (time ?? "").trim().isNotEmpty || (distance ?? "").trim().isNotEmpty,
    setLoggedAt: newer.setLoggedAt ?? older.setLoggedAt,
    firstSideReps: newer.firstSideReps ?? older.firstSideReps,
    otherSideReps: newer.otherSideReps ?? older.otherSideReps,
    firstSideWeight: newer.firstSideWeight ?? older.firstSideWeight,
    otherSideWeight: newer.otherSideWeight ?? older.otherSideWeight,
    firstSideTime: newer.firstSideTime ?? older.firstSideTime,
    otherSideTime: newer.otherSideTime ?? older.otherSideTime,
    repsAt: newer.repsAt ?? older.repsAt,
    weightAt: newer.weightAt ?? older.weightAt,
    timeAt: newer.timeAt ?? older.timeAt,
    distanceAt: newer.distanceAt ?? older.distanceAt,
    clearedFields: cleared.toList(),
  );
}

/// Watch finish must not replace a confirmed watch log with a partial phone log.
WorkoutLogEntry watchFinishEntry({
  required WorkoutLogEntry phone,
  required WorkoutLogEntry? existing,
}) {
  if (existing == null) return phone;
  return mergeWatchLogs(existing, phone);
}
