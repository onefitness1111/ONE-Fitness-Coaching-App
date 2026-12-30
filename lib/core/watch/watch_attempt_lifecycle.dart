/// Attempt start, finish ordering, and discard for one phone session.
/// The session screen calls these methods. It does not start the attempt itself.
class WatchAttemptLifecycle {
  WatchAttemptLifecycle({required this.startAttempt, required this.endAttempt});

  final Future<String> Function(String attemptId) startAttempt;
  final Future<void> Function(String attemptId) endAttempt;

  Future<void>? _starting;
  String pinnedId = "";
  bool watchSession = false;

  /// Pin the local id immediately so the first set queues on the watch path
  /// even if the start RPC is still in flight or the phone is offline.
  void pinLocal(String attemptId) {
    if (attemptId.isEmpty) return;
    watchSession = true;
    if (pinnedId.isEmpty) pinnedId = attemptId;
  }

  Future<void> ensureStarted(String attemptId) {
    pinLocal(attemptId);
    return _starting ??= _start(attemptId);
  }

  Future<void> _start(String attemptId) async {
    try {
      final canonical = await startAttempt(attemptId);
      if (canonical.isNotEmpty) pinnedId = canonical;
    } catch (_) {
      // Keep the local id. Queued watch writes retry; they do not fall back.
    }
  }

  /// Finish waits for the in-flight start so Set 1 is not dropped.
  Future<void> beforeFinish() async {
    final starting = _starting;
    if (starting != null) await starting;
  }

  Future<void> discard() async {
    await beforeFinish();
    final id = pinnedId;
    if (id.isEmpty) return;
    try {
      await endAttempt(id);
    } catch (_) {}
    pinnedId = "";
    watchSession = false;
    _starting = null;
  }
}
