import "../live_log/live_log_sync.dart";

/// Attempt start, finish ordering, and discard for one phone day.
/// State is keyed to the day and attempt that created it. A late start from a
/// previous day cannot pin onto the next day.
class WatchAttemptLifecycle {
  WatchAttemptLifecycle({required this.startAttempt, required this.endAttempt});

  final Future<String> Function(String attemptId) startAttempt;
  final Future<void> Function(String attemptId) endAttempt;

  Future<void>? _starting;
  String dayId = "";
  String attemptKey = "";
  String pinnedId = "";
  bool watchSession = false;
  int _generation = 0;

  /// Bind this lifecycle to the day and attempt now on screen.
  void bind(String nextDayId, String nextAttemptId) {
    if (dayId == nextDayId && attemptKey == nextAttemptId) return;
    reset();
    dayId = nextDayId;
    attemptKey = nextAttemptId;
  }

  void reset() {
    _generation++;
    pinnedId = "";
    watchSession = false;
    _starting = null;
    dayId = "";
    attemptKey = "";
    LiveLogOutbox.pendingAttemptStart = null;
  }

  void pinLocal(String attemptId) {
    if (attemptId.isEmpty) return;
    watchSession = true;
    if (pinnedId.isEmpty) pinnedId = attemptId;
  }

  /// The attempt id for the day currently bound. A watch-opened id wins over
  /// the phone's local id, including after bind-then-open.
  String attemptIdForDay({String sharedAttempt = "", String localAttempt = ""}) {
    if (sharedAttempt.isNotEmpty) return sharedAttempt;
    if (pinnedId.isNotEmpty) return pinnedId;
    if (attemptKey.isNotEmpty) return attemptKey;
    return localAttempt;
  }

  Future<void> ensureStarted(String attemptId) {
    pinLocal(attemptId);
    final generation = _generation;
    return _starting ??= _start(attemptId, generation);
  }

  Future<void> _start(String attemptId, int generation) async {
    try {
      final canonical = await startAttempt(attemptId);
      if (generation != _generation) return;
      if (canonical.isNotEmpty) pinnedId = canonical;
    } catch (_) {
      // Keep the local id. Queued watch writes retry; they do not fall back.
    } finally {
      if (generation == _generation && identical(LiveLogOutbox.pendingAttemptStart, _starting)) {
        LiveLogOutbox.pendingAttemptStart = null;
      }
    }
  }

  Future<void> beforeFinish() async {
    final starting = _starting;
    if (starting != null) await starting;
  }

  Future<void> discard({String fallbackAttemptId = ""}) async {
    await beforeFinish();
    final id = pinnedId.isNotEmpty ? pinnedId : fallbackAttemptId;
    if (id.isEmpty) return;
    try {
      await endAttempt(id);
    } catch (_) {}
    reset();
  }
}
