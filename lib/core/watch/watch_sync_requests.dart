/// Exact phone HTTP contract for watch sharing.
class WatchSyncRequests {
  WatchSyncRequests._();

  static const legacyLiveColumns =
      "exercise_name,set_num,reps,weight,reps_at,weight_at,ended_at,attempt_id";
  static const watchLiveColumns =
      "exercise_name,set_num,reps,weight,reps_at,weight_at,ended_at,attempt_id,time_text,time_at,distance_text,distance_at,revision,reps_cleared,weight_cleared,time_cleared,distance_cleared,first_side_reps,first_side_reps_at,first_side_reps_cleared,other_side_reps,other_side_reps_at,other_side_reps_cleared,first_side_weight,first_side_weight_at,first_side_weight_cleared,other_side_weight,other_side_weight_at,other_side_weight_cleared,first_side_time,first_side_time_at,first_side_time_cleared,other_side_time,other_side_time_at,other_side_time_cleared,completed,completed_at";

  static const capabilityRpc = "watch_sync_capability";
  static const ownSetRpc = "watch_upsert_own_set";
  static const coachSetRpc = "watch_upsert_coach_set";
  static const legacySetRpc = "upsert_live_set";
  static const watchLogRpc = "append_watch_workout_log";
  static const legacyLogRpc = "append_workout_log";
  static const openAttemptRpc = "watch_open_attempt";
  static const startAttemptRpc = "watch_start_attempt";
  static const endAttemptRpc = "watch_end_attempt";
  static const commentRpc = "watch_set_workout_comment";
  static const closeOtherDaysRpc = "watch_close_other_days";

  /// Client writes omit p_client. Coach writes include it.
  static String watchSetRpc({required bool coachWrite}) =>
      coachWrite ? coachSetRpc : ownSetRpc;

  static Map<String, dynamic> watchSetParams(
    Map<String, dynamic> op, {
    required bool coachWrite,
  }) {
    final field = (op["field"] ?? "").toString();
    final textField = field == "time" ||
        field == "distance" ||
        field == "firstSideTime" ||
        field == "otherSideTime";
    return {
      if (coachWrite) "p_client": op["client"],
      "p_date": op["date"],
      "p_day": op["day"],
      "p_program": op["program"],
      "p_exercise": op["exercise"],
      "p_set": op["set"],
      "p_field": op["field"],
      "p_value": op["value"],
      "p_at": op["at"],
      "p_attempt": op["attempt"],
      if (textField) "p_text": op["text"],
      "p_cleared": op["value"] == null && (op["text"] == null || op["text"].toString().isEmpty),
    };
  }

  static Map<String, dynamic> legacySetParams(Map<String, dynamic> op) => {
        "p_client": op["client"],
        "p_date": op["date"],
        "p_day": op["day"],
        "p_program": op["program"],
        "p_exercise": op["exercise"],
        "p_set": op["set"],
        "p_field": op["field"],
        "p_value": op["value"],
        "p_at": op["at"],
      };

  static Map<String, dynamic> startAttemptParams({
    required String clientId,
    required String date,
    required String dayId,
    required String programId,
    required String attemptId,
    String? startedAt,
  }) =>
      {
        "p_client": clientId,
        "p_date": date,
        "p_day": dayId,
        "p_program": programId,
        "p_attempt_id": attemptId,
        if (startedAt != null) "p_started_at": startedAt,
      };

  /// Canonical attempt id from a start or upsert response. Empty when absent.
  static String canonicalAttemptId(Object? response) {
    if (response is Map) {
      final id = (response["attempt_id"] ?? "").toString();
      if (id.isNotEmpty) return id;
      final row = response["row"];
      if (row is Map) return (row["attempt_id"] ?? "").toString();
    }
    return "";
  }

  static bool missingCapability({String? code, String? message}) {
    final text = message ?? "";
    return code == "PGRST202" || text.contains("Could not find the function");
  }

  /// Watch RPC authorization failures arrive as HTTP 400 / P0001, not 403.
  static bool watchSharedAuthRejected({String? code, String? message}) {
    final text = (message ?? "").toLowerCase();
    return code == "P0001" || code == "42501" || text.contains("not allowed");
  }

  /// Expired or invalid JWT. These stay queued and retry after a new token.
  static bool watchSharedAuthRetry({String? code, String? message}) {
    final raw = code ?? "";
    final text = (message ?? "").toLowerCase();
    return raw == "PGRST301" ||
        raw == "PGRST303" ||
        raw == "401" ||
        text.contains("jwt");
  }

  /// Transient watch-shared failures. PostgREST 2.9.1 puts the body SQLSTATE
  /// in [code], so a 500 can arrive as XX000 or 57014 rather than "500".
  static bool watchSharedTransient({String? code, String? message}) {
    final raw = code ?? "";
    final status = int.tryParse(raw);
    if (status == 429 || (status != null && status >= 500 && status <= 599)) {
      return true;
    }
    return raw.startsWith("08") ||
        raw.startsWith("40") ||
        raw.startsWith("53") ||
        raw.startsWith("57") ||
        raw.startsWith("58") ||
        raw.startsWith("XX") ||
        raw.startsWith("PGRST00");
  }
}
