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

LoggedSet _mergeSet(LoggedSet? older, LoggedSet newer) {
  if (older == null) return newer;
  final oldAt = _at(older.setLoggedAt);
  final newAt = _at(newer.setLoggedAt);
  // A blank set with no stamp was not edited. A blank set with a newer stamp
  // is an intentional clear.
  if (_blank(newer) && newAt == null) return older;
  if (newAt != null && (oldAt == null || !newAt.isBefore(oldAt))) return newer;
  if (oldAt != null && (newAt == null || oldAt.isAfter(newAt))) {
    return LoggedSet(
      setNum: older.setNum,
      targetReps: older.targetReps,
      completedReps: older.completedReps ?? newer.completedReps,
      completedWeight: older.completedWeight ?? newer.completedWeight,
      completedTime: older.completedTime ?? newer.completedTime,
      completedDistance: older.completedDistance ?? newer.completedDistance,
      completed: older.completed || newer.completed,
      setLoggedAt: older.setLoggedAt ?? newer.setLoggedAt,
      firstSideReps: older.firstSideReps ?? newer.firstSideReps,
      otherSideReps: older.otherSideReps ?? newer.otherSideReps,
      firstSideWeight: older.firstSideWeight ?? newer.firstSideWeight,
      otherSideWeight: older.otherSideWeight ?? newer.otherSideWeight,
      firstSideTime: older.firstSideTime ?? newer.firstSideTime,
      otherSideTime: older.otherSideTime ?? newer.otherSideTime,
    );
  }
  return newer;
}

/// Watch finish must not replace a confirmed watch log with a partial phone log.
WorkoutLogEntry watchFinishEntry({
  required WorkoutLogEntry phone,
  required WorkoutLogEntry? existing,
}) {
  if (existing == null) return phone;
  return mergeWatchLogs(existing, phone);
}
