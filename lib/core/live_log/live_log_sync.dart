import "dart:async";
import "dart:convert";
import "package:flutter/foundation.dart";
import "package:shared_preferences/shared_preferences.dart";
import "package:supabase_flutter/supabase_flutter.dart";
import "package:uuid/uuid.dart";
import "../supabase/supabase_service.dart";
import "current_live_day.dart";
import "../watch/watch_sync_capability.dart";
import "../watch/watch_sync_requests.dart";
import "../watch/watch_bridge.dart";

/// One set's live values. Reps and weight each carry the time they were last
/// changed, so the two fields merge independently and the newest edit wins.
class LiveSetValue {
  LiveSetValue({this.reps, this.repsAt, this.weight, this.weightAt});
  int? reps;
  DateTime? repsAt;
  double? weight;
  DateTime? weightAt;
  String? time;
  DateTime? timeAt;
  String? distance;
  DateTime? distanceAt;
  int? firstSideReps;
  DateTime? firstSideRepsAt;
  int? otherSideReps;
  DateTime? otherSideRepsAt;
  double? firstSideWeight;
  DateTime? firstSideWeightAt;
  double? otherSideWeight;
  DateTime? otherSideWeightAt;
  bool? completed;
  DateTime? completedAt;
  int revision = 0;
}

class LiveNote {
  const LiveNote({
    required this.id,
    required this.exercise,
    required this.authorId,
    required this.authorName,
    required this.authorRole,
    required this.body,
    required this.createdAt,
  });
  final String id;
  final String exercise;
  final String authorId;
  final String authorName;
  final String authorRole;
  final String body;
  final DateTime createdAt;
}

/// A newer value for the same set field replaces the one still waiting.
/// A different set, or the other field, is kept. Nothing is added twice.
String liveLogOpKey(Map<String, dynamic> op) =>
    "${op["client"]}|${op["date"]}|${op["day"]}|${op["exercise"]}|${op["set"]}|${op["field"]}|${op["attempt"] ?? ""}";

bool sameLiveLogOp(Map<String, dynamic> a, Map<String, dynamic> b) =>
    (a["opId"] ?? "") == (b["opId"] ?? "") && (a["revision"] ?? 0) == (b["revision"] ?? 0);

int _issuedRevision = 0;
final Map<String, int> _revisionHighWater = {};

List<Map<String, dynamic>> queueLiveLogOp(List<Map<String, dynamic>> waiting, Map<String, dynamic> op) {
  final next = [for (final item in waiting) Map<String, dynamic>.from(item)];
  final queued = Map<String, dynamic>.from(op);
  if (queued["t"] == "set") {
    final key = liveLogOpKey(queued);
    var seen = _revisionHighWater[key] ?? 0;
    if (_issuedRevision > seen) seen = _issuedRevision;
    for (final item in next) {
      if (item["t"] == "set" && liveLogOpKey(item) == key) {
        final rev = (item["revision"] as num?)?.toInt() ?? 0;
        if (rev > seen) seen = rev;
      }
      final issued = (item["revision"] as num?)?.toInt() ?? 0;
      if (issued > seen) seen = issued;
    }
    final previous = next.cast<Map<String, dynamic>?>().firstWhere(
      (item) => item != null && item["t"] == "set" && liveLogOpKey(item) == key,
      orElse: () => null,
    );
    final sameEdit = previous != null &&
        previous["opId"] == queued["opId"] &&
        previous["revision"] == queued["revision"] &&
        previous["value"] == queued["value"] &&
        previous["text"] == queued["text"];
    if (!sameEdit) {
      queued["opId"] = const Uuid().v4();
      queued["revision"] = seen + 1;
      _issuedRevision = queued["revision"] as int;
      _revisionHighWater[key] = _issuedRevision;
    }
    next.removeWhere((o) => o["t"] == "set" && liveLogOpKey(o) == key);
  } else {
    queued["opId"] ??= const Uuid().v4();
    queued["revision"] ??= 1;
  }
  next.add(queued);
  return next;
}

/// Entries waiting to reach the server. Persisted on the phone, so a dropped
/// connection (or the app being closed) loses nothing: everything is retried,
/// in order, until it lands. The server applies each entry idempotently, so a
/// retry can never double-count or overwrite a newer edit.
class LiveLogOutbox {
  /// Last authoritative row returned by upsert_live_set_v2, if the migration is applied.
  static Object? lastAuthoritative;
  static String lastCanonicalAttempt = "";
  static final List<void Function(Object row, Map<String, dynamic> op)> _authoritativeListeners = [];
  static void Function(Object row, Map<String, dynamic> op)? get onAuthoritative =>
      _authoritativeListeners.isEmpty ? null : _authoritativeListeners.last;
  static set onAuthoritative(void Function(Object row, Map<String, dynamic> op)? listener) {
    _authoritativeListeners.clear();
    if (listener != null) _authoritativeListeners.add(listener);
  }

  static void addAuthoritativeListener(void Function(Object row, Map<String, dynamic> op) listener) {
    if (!_authoritativeListeners.contains(listener)) _authoritativeListeners.add(listener);
  }

  static void removeAuthoritativeListener(void Function(Object row, Map<String, dynamic> op) listener) {
    _authoritativeListeners.remove(listener);
  }

  static void onAccountChanged() {
    _generation++;
  }

  LiveLogOutbox._();
  static const _key = "live_log_outbox_v1";
  static const _revisionKey = "live_log_outbox_revision_v1";
  static int _generation = 0;
  static String? _flushUser;

  static List<Map<String, dynamic>>? _ops;
  static bool _flushing = false;
  static Timer? _retry;
  static final ValueNotifier<int> pending = ValueNotifier<int>(0);
  static int pendingCount = 0;
  static int heldCount = 0;

  /// After this many transient watch-shared failures, later ops may proceed
  /// while the failing op stays queued.
  static const watchSharedRetryBound = 3;

  @visibleForTesting
  static String? debugUserId;
  @visibleForTesting
  static Future<void> Function(Map<String, dynamic> op)? debugSend;
  @visibleForTesting
  static Duration? debugRetryDelay;
  @visibleForTesting
  static Future<bool> Function()? debugCapability;

  @visibleForTesting
  static void resetForTest() {
    _retry?.cancel();
    _retry = null;
    _ops = null;
    _flushing = false;
    debugUserId = null;
    debugSend = null;
    debugRetryDelay = null;
    debugCapability = null;
    pendingAttemptStart = null;
    attemptCapability.clear();
    lastAuthoritative = null;
    _authoritativeListeners.clear();
    _generation = 0;
    _flushUser = null;
    pending.value = 0;
    pendingCount = 0;
    heldCount = 0;
    _issuedRevision = 0;
    _revisionHighWater.clear();
  }

  static Future<List<Map<String, dynamic>>> _load() async {
    final cached = _ops;
    if (cached != null) return cached;
    var list = <Map<String, dynamic>>[];
    try {
      final raw = (await SharedPreferences.getInstance()).getString(_key);
      if (raw != null) {
        list = (jsonDecode(raw) as List).map((e) => (e as Map).cast<String, dynamic>()).toList();
      }
    } catch (_) {}
    var changed = false;
    for (final op in list) {
      if ((op["opId"] ?? "").toString().isEmpty) {
        op["opId"] = const Uuid().v4();
        op["revision"] ??= 1;
        changed = true;
      }
    }
    _ops = list;
    try {
      final prefs = await SharedPreferences.getInstance();
      _issuedRevision = prefs.getInt(_revisionKey) ?? _issuedRevision;
      final water = prefs.getString("${_revisionKey}_high");
      if (water != null) {
        final decoded = jsonDecode(water);
        if (decoded is Map) {
          decoded.forEach((key, value) {
            _revisionHighWater[key.toString()] = (value as num).toInt();
          });
        }
      }
    } catch (_) {}
    _publishCounts();
    if (changed) await _save();
    return list;
  }

  static String? _userId() {
    if (debugUserId != null) return debugUserId;
    if (!SupabaseService.isReady) return null;
    return SupabaseService.currentUser?.id;
  }

  static void _publishCounts() {
    final ops = _ops ?? const [];
    final me = _userId();
    pending.value = ops.length;
    pendingCount = ops.where((op) => op["held"] != true && (me == null || op["by"] == me)).length;
    heldCount = ops.where((op) => op["held"] == true && (me == null || op["by"] == me)).length;
  }

  static Future<void> _save() async {
    final ops = _ops ?? const [];
    _publishCounts();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_key, jsonEncode(ops));
      await prefs.setInt(_revisionKey, _issuedRevision);
      await prefs.setString("${_revisionKey}_high", jsonEncode(_revisionHighWater));
    } catch (_) {}
  }

  /// Opens the queue from disk (so entries left from a previous run are retried).
  static Future<void> init() async {
    await _load();
    if (_ops!.isNotEmpty) unawaited(flush());
  }

  /// Phone UI is unchanged. Held watch-shared ops stay on disk and retry
  /// after the next successful capability check. The finished workout save
  /// still writes the local set values even if a live upsert stayed held.
  static Future<void> retryHeldAfterCapability() async {
    final on = await (debugCapability ?? WatchSyncCapability.reprobe)();
    if (!on) return;
    final me = _userId();
    if (me == null) return;
    final ops = await _load();
    var changed = false;
    for (var i = 0; i < ops.length; i++) {
      final op = ops[i];
      final watchShared = op["t"] == "set" && (op["attempt"] ?? "").toString().isNotEmpty;
      if (watchShared && op["held"] == true && op["by"] == me) {
        final heldAt = DateTime.tryParse((op["at"] ?? "").toString());
        final newer = ops.any((other) {
          if (identical(other, op) || other["held"] == true) return false;
          if (other["t"] != "set" || other["by"] != me) return false;
          if (other["exercise"] != op["exercise"] || other["set"] != op["set"] || other["field"] != op["field"]) return false;
          final otherAt = DateTime.tryParse((other["at"] ?? "").toString());
          final otherRev = (other["revision"] as num?)?.toInt() ?? 0;
          final heldRev = (op["revision"] as num?)?.toInt() ?? 0;
          return (otherAt != null && heldAt != null && otherAt.isAfter(heldAt)) || otherRev > heldRev;
        });
        if (newer) {
          ops[i] = Map<String, dynamic>.from(op)..["drop"] = true;
        } else {
          ops[i] = Map<String, dynamic>.from(op)..remove("held");
        }
        changed = true;
      }
    }
    if (!changed) return;
    ops.removeWhere((op) => op["drop"] == true);
    _ops = ops;
    await _save();
    unawaited(flush());
  }

  /// Rewrite queued ops that still carry an offline attempt id after the
  /// server aliases that id onto the canonical attempt.
  static Future<void> adoptAttempt(String oldAttempt, String canonicalAttempt) async {
    if (oldAttempt.isEmpty || canonicalAttempt.isEmpty || oldAttempt == canonicalAttempt) return;
    final ops = await _load();
    var changed = false;
    for (final op in ops) {
      if ((op["attempt"] ?? "").toString() == oldAttempt) {
        op["attempt"] = canonicalAttempt;
        changed = true;
      }
    }
    if (!changed) return;
    _ops = ops;
    await _save();
  }

  /// Coach sets typed before the watch attempt existed must ride the same attempt.
  static Future<void> stampAttempt({
    required String clientId,
    required String date,
    required String dayId,
    required String attemptId,
  }) async {
    if (attemptId.isEmpty) return;
    final ops = await _load();
    var changed = false;
    for (final op in ops) {
      if (op["t"] == "set" &&
          op["client"] == clientId &&
          op["date"] == date &&
          op["day"] == dayId &&
          (op["attempt"] ?? "").toString().isEmpty) {
        op["attempt"] = attemptId;
        changed = true;
      }
    }
    if (changed) {
      _ops = ops;
      await _save();
      unawaited(flush());
    }
  }

  static Future<void> add(Map<String, dynamic> op) async {
    final ops = await _load();
    _ops = queueLiveLogOp(ops, op);
    await _save();
    unawaited(flush());
  }

  static bool _capabilityLost(Object e) {
    if (e is! PostgrestException) return false;
    final code = e.code ?? "";
    return code == "42501" || code == "PGRST202" || e.message.contains("Could not find the function");
  }

  static bool _transient(Object e) {
    if (e is PostgrestException) {
      // Only a rejected token is worth retrying; the rest (permissions, bad
      // data) would fail forever and block everything behind them.
      final code = e.code ?? "";
      final message = e.message.toLowerCase();
      return code == "PGRST301" ||
          code == "40P01" ||
          code == "40001" ||
          message.contains("jwt") ||
          message.contains("deadlock");
    }
    return true; // no network, timeout, etc.
  }

  static bool _respectBackoff = false;

  static Future<void> flush({bool respectBackoff = false}) async {
    if (_flushing) return;
    _respectBackoff = respectBackoff;
    if (debugSend == null && !SupabaseService.isReady) return;
    final me = _userId();
    if (me == null) return;
    if (_flushUser != null && _flushUser != me) _generation++;
    _flushUser = me;
    _flushing = true;
    _retry?.cancel();
    var failed = false;
    var retrySeconds = 6;
    int? soonestBackoff;
    final generation = _generation;
    var drainAgain = false;
    try {
      final snapshot = [for (final item in await _load()) Map<String, dynamic>.from(item)];
      for (final submitted in snapshot) {
        final currentUser = _userId();
        if (currentUser != me || generation != _generation) {
          failed = true;
          break;
        }
        final ops = await _load();
        final index = ops.indexWhere((item) => sameLiveLogOp(item, submitted));
        if (index < 0) continue;
        var op = ops[index];
        if (op["awaitCapability"] == true) {
          final resolved = await _resolveAwaiting(op);
          if (!resolved) {
            failed = true;
            continue;
          }
          final fresh = await _load();
          final freshIndex = fresh.indexWhere((item) => sameLiveLogOp(item, op));
          if (freshIndex < 0) continue;
          op = fresh[freshIndex];
        }
        final watchShared = op["t"] == "set" && (op["attempt"] ?? "").toString().isNotEmpty;
        if (op["by"] != me) continue;
        // Held and backoff state belongs to watch-shared writes only.
        // A legacy phone, web, or Android op is never delayed by that state.
        if (watchShared && op["held"] == true) continue;
        final retryAt = DateTime.tryParse((op["retryAt"] ?? "").toString());
        if (watchShared && _respectBackoff && retryAt != null && retryAt.isAfter(DateTime.now().toUtc())) {
          failed = true;
          final remaining = retryAt.difference(DateTime.now().toUtc()).inSeconds;
          soonestBackoff = soonestBackoff == null ? remaining : (remaining < soonestBackoff ? remaining : soonestBackoff);
          continue;
        }
        try {
          await (debugSend ?? _send)(op);
          final stored = lastAuthoritative;
          lastAuthoritative = null;
          final afterUser = _userId();
          if (afterUser != me || generation != _generation) {
            failed = true;
            break;
          }
          if (stored != null) {
            final canonical = WatchSyncRequests.canonicalAttemptId(stored);
            final submittedAttempt = (op["attempt"] ?? "").toString();
            if (canonical.isNotEmpty && submittedAttempt.isNotEmpty && canonical != submittedAttempt) {
              await adoptAttempt(submittedAttempt, canonical);
              op = Map<String, dynamic>.from(op)..["attempt"] = canonical;
            }
            for (final listener in List.of(_authoritativeListeners)) {
              listener(stored, op);
            }
          }
          final current = await _load();
          current.removeWhere((item) => sameLiveLogOp(item, op));
          _ops = current;
          await _save();
        } catch (e) {
          final afterUser = _userId();
          if (afterUser != me || generation != _generation) {
            failed = true;
            break;
          }
          final current = await _load();
          final liveIndex = current.indexWhere((item) => sameLiveLogOp(item, op));
          if (liveIndex < 0) continue;
          final live = current[liveIndex];
          final watchShared = live["t"] == "set" && (live["attempt"] ?? "").toString().isNotEmpty;
          if (watchShared && _capabilityLost(e)) {
            final stillOn = await (debugCapability ?? WatchSyncCapability.reprobe)();
            if ((_userId()) != me || generation != _generation) {
              failed = true;
              break;
            }
            if (!stillOn) {
              failed = true;
              break;
            }
            current[liveIndex] = {...live, "held": true};
            _ops = current;
            await _save();
            continue;
          }
          if (watchShared) {
            final code = e is PostgrestException ? e.code : null;
            final message = e is PostgrestException ? e.message : e.toString();
            if (WatchSyncRequests.watchSharedAuthRetry(code: code, message: message)) {
              failed = true;
              break;
            }
            final transient = e is! PostgrestException ||
                WatchSyncRequests.watchSharedTransient(code: code, message: message);
            if (transient) {
              final tries = ((live["tries"] as num?)?.toInt() ?? 0) + 1;
              retrySeconds = _backoffSeconds(tries);
              current[liveIndex] = {
                ...live,
                "tries": tries,
                "retryAt": DateTime.now().toUtc().add(Duration(seconds: retrySeconds)).toIso8601String(),
              };
              _ops = current;
              await _save();
              failed = true;
              if (tries >= watchSharedRetryBound) continue;
              break;
            }
            current[liveIndex] = {...live, "held": true};
            _ops = current;
            await _save();
            continue;
          }
          // Phone-only, web, and Android ops keep the pre-watch behavior:
          // retry a transient failure, otherwise drop the rejected entry.
          if (_transient(e)) {
            failed = true;
            break;
          }
          if (kDebugMode) debugPrint("[live log] dropped entry: $e");
          current.removeWhere((item) => sameLiveLogOp(item, live));
          _ops = current;
          await _save();
        }
      }
      final leftover = await _load();
      drainAgain = leftover.any((item) => item["by"] == me && item["held"] != true && !snapshot.any((sent) => sameLiveLogOp(sent, item)));
    } finally {
      _flushing = false;
    }
    if (drainAgain) {
      unawaited(flush());
    } else if (failed) {
      if (soonestBackoff != null) retrySeconds = soonestBackoff < 1 ? 1 : soonestBackoff;
      final delay = debugRetryDelay ?? Duration(seconds: retrySeconds);
      _retry = Timer(delay, () => unawaited(flush(respectBackoff: true)));
    }
  }

  static int _backoffSeconds(int tries) {
    final shift = tries < 1 ? 0 : tries - 1;
    final seconds = 1 << (shift > 5 ? 5 : shift);
    return seconds > 32 ? 32 : seconds;
  }

  static Future<void>? pendingAttemptStart;

  /// Confirmed capability for an attempt. True is watch, false is legacy.
  static final Map<String, bool> attemptCapability = {};

  /// Resolve every unresolved op for this attempt the same way. Returns false
  /// while capability is still unknown, leaving the ops queued.
  static Future<bool> _resolveAwaiting(Map<String, dynamic> op) async {
    final attempt = (op["attempt"] ?? "").toString();
    var on = attempt.isNotEmpty ? attemptCapability[attempt] : null;
    if (on == null) {
      if (debugCapability != null) {
        on = await debugCapability!();
      } else {
        await WatchSyncCapability.reprobe();
        if (WatchSyncCapability.unknown || WatchSyncCapability.cached == null) return false;
        on = WatchSyncCapability.cached == true;
      }
      if (attempt.isNotEmpty) attemptCapability[attempt] = on;
    }
    final ops = await _load();
    for (var i = 0; i < ops.length; i++) {
      final item = ops[i];
      if (item["awaitCapability"] != true) continue;
      if ((item["attempt"] ?? "").toString() != attempt) continue;
      final next = Map<String, dynamic>.from(item)..remove("awaitCapability");
      if (!on) next.remove("attempt");
      ops[i] = next;
    }
    _ops = ops;
    await _save();
    return true;
  }

  static Future<void> _send(Map<String, dynamic> op) async {
    final c = SupabaseService.client;
    if (op["t"] == "set") {
      final attempt = (op["attempt"] ?? "").toString();
      final pending = pendingAttemptStart;
      if (attempt.isNotEmpty && pending != null) await pending;
      if (attempt.isNotEmpty) {
        final coachWrite = op["client"] != op["by"];
        final row = await c
            .rpc(
              WatchSyncRequests.watchSetRpc(coachWrite: coachWrite),
              params: WatchSyncRequests.watchSetParams(op, coachWrite: coachWrite),
            )
            .timeout(const Duration(seconds: 15));
        LiveLogOutbox.lastAuthoritative = row;
        final canonical = WatchSyncRequests.canonicalAttemptId(row);
        if (canonical.isNotEmpty) LiveLogOutbox.lastCanonicalAttempt = canonical;
      } else {
        await c
            .rpc(WatchSyncRequests.legacySetRpc, params: WatchSyncRequests.legacySetParams(op))
            .timeout(const Duration(seconds: 15));
      }
      return;
    }
    if (op["t"] == "note") {
      await c
          .from("live_log_notes")
          .upsert(
            {
              "id": op["id"],
              "client_id": op["client"],
              "log_date": op["date"],
              "day_id": op["day"],
              "exercise_name": op["exercise"],
              "author_id": op["by"],
              "author_role": op["role"],
              "author_name": op["name"],
              "body": op["body"],
              "created_at": op["at"],
            },
            onConflict: "id",
            ignoreDuplicates: true,
          )
          .timeout(const Duration(seconds: 15));
    }
  }
}

/// The shared live log for one client's one program day on one date.
/// Everyone who opens the same client / date / day sees and edits the same
/// rows: the controller loads them, listens for changes, and sends this
/// device's edits through [LiveLogOutbox].
class LiveLogController {
  LiveLogController({
    required this.clientId,
    required this.date,
    required this.dayId,
    required this.programId,
    required this.myName,
    required this.myRole,
    this.attemptId = "",
  });

  final String clientId;
  final String date; // yyyy-MM-dd
  final String dayId;
  final String programId;
  final String myName;
  final String myRole; // client | coach | owner
  /// Empty unless a paired watch is sharing this attempt. No-watch phones
  /// keep the current live-set key.
  final String attemptId;
  String sharedAttempt = "";

  final Map<String, LiveSetValue> sets = {};
  final List<LiveNote> notes = [];

  /// Bumps whenever someone ELSE's change (or the first load) changes the data.
  final ValueNotifier<int> remoteTick = ValueNotifier<int>(0);

  /// Bumps when notes change (including your own).
  final ValueNotifier<int> notesTick = ValueNotifier<int>(0);

  RealtimeChannel? _channel;
  Timer? _poll;
  bool _disposed = false;

  String get _me {
    if (!SupabaseService.isReady) return "";
    return SupabaseService.currentUser?.id ?? "";
  }

  static String key(String exercise, int setNum) => "${exercise}__$setNum";

  Future<void> start() async {
    LiveLogOutbox.addAuthoritativeListener(applyAuthoritative);
    await LiveLogOutbox.init();
    sharedAttempt = attemptId;
    await WatchSyncCapability.loadCache();
    // Ordinary phone-only logging does not probe. Coach and watch sessions
    // revalidate capability so a cached true cannot survive rollback.
    final me = SupabaseService.isReady ? (SupabaseService.currentUser?.id ?? "") : "";
    final coachView = me.isNotEmpty && me != clientId;
    final ownWatch = me.isNotEmpty && me == clientId && await WatchBridge.isWatchAvailable();
    if (sharedAttempt.isEmpty && (WatchSyncCapability.cached == true || coachView || ownWatch)) {
      if (coachView || ownWatch || WatchSyncCapability.cached == true) {
        await WatchSyncCapability.reprobe();
      }
      if (WatchSyncCapability.cached == true) {
        try {
          final found = await SupabaseService.client.rpc("watch_open_attempt", params: {
            "p_client": clientId,
            "p_date": date,
            "p_day": dayId,
          });
          sharedAttempt = (found ?? "").toString();
        } catch (_) {}
        unawaited(LiveLogOutbox.retryHeldAfterCapability());
      }
    }
    await _reload();
    // A widget test, or a cold start before SupabaseService.initialize, has
    // no client. Subscribing from this unawaited future would throw, and
    // the poll below would keep running after the screen is gone.
    if (!SupabaseService.isReady || _disposed) return;
    final name = "live_log_${clientId}_${date}_${dayId.hashCode}_${DateTime.now().microsecondsSinceEpoch}";
    _channel = SupabaseService.client.channel(name);
    final tables = <String>["live_set_logs", "live_log_notes"];
    if (WatchSyncCapability.cached == true) tables.add("watch_attempts");
    if (sharedAttempt.isNotEmpty && WatchSyncCapability.cached == true) tables.add("watch_live_sets");
    for (final table in tables) {
      _channel!.onPostgresChanges(
        event: PostgresChangeEvent.all,
        schema: "public",
        table: table,
        filter: PostgresChangeFilter(type: PostgresChangeFilterType.eq, column: "client_id", value: clientId),
        callback: (payload) {
          final rec = payload.newRecord;
          if (rec.isNotEmpty && (rec["log_date"]?.toString() != date || rec["day_id"]?.toString() != dayId)) return;
          if (rec.isNotEmpty && programId.isNotEmpty && rec["program_id"] != null && rec["program_id"].toString() != programId) return;
          if (table == "watch_attempts") {
            final id = (rec["attempt_id"] ?? "").toString();
            if (id.isNotEmpty && (rec["day_id"]?.toString() == dayId) && (rec["status"]?.toString() == "open")) {
              sharedAttempt = id;
              _ensureWatchChannel();
              unawaited(_reload());
            }
            return;
          }
          if (table == "live_set_logs" || table == "watch_live_sets") {
            if (rec.isNotEmpty) _applyRow(rec);
            _bumpRemote();
          } else {
            if (rec.isNotEmpty) _applyNote(rec);
            notesTick.value++;
          }
        },
      );
    }
    _channel!.subscribe((status, error) {
      // On (re)connect, catch up on anything missed and push anything queued.
      if (status == RealtimeSubscribeStatus.subscribed && !_disposed) {
        unawaited(_reload());
        unawaited(LiveLogOutbox.flush());
        unawaited(LiveLogOutbox.retryHeldAfterCapability());
      }
    });
    // Safety net behind the realtime socket (e.g. a mobile network handover).
    _poll = Timer.periodic(const Duration(seconds: 20), (_) => unawaited(_reload()));
  }

  RealtimeChannel? _watchChannel;
  RealtimeChannel? _attemptsChannel;
  String _watchChannelAttempt = "";

  void _ensureAttemptsChannel() {
    if (_attemptsChannel != null || WatchSyncCapability.cached != true || !SupabaseService.isReady) return;
    final channel = SupabaseService.client.channel(
      "watch_attempts_${clientId}_${dayId.hashCode}_${DateTime.now().microsecondsSinceEpoch}",
    );
    channel.onPostgresChanges(
      event: PostgresChangeEvent.all,
      schema: "public",
      table: "watch_attempts",
      filter: PostgresChangeFilter(type: PostgresChangeFilterType.eq, column: "client_id", value: clientId),
      callback: (payload) {
        final rec = payload.newRecord;
        final id = (rec["attempt_id"] ?? "").toString();
        if (id.isNotEmpty && rec["day_id"]?.toString() == dayId && rec["status"]?.toString() == "open") {
          attachWatchAttempt(id);
          unawaited(_reload());
        }
      },
    );
    _attemptsChannel = channel;
    channel.subscribe();
  }
  final List<Map<String, dynamic>> _coachSessionEdits = [];
  String _coachPushedAttempt = "";

  /// Pin a discovered or started attempt and attach its live-set channel now.
  void attachWatchAttempt(String id) {
    if (id.isEmpty) return;
    sharedAttempt = id;
    _ensureWatchChannel();
  }

  void _ensureWatchChannel() {
    if (sharedAttempt.isEmpty || WatchSyncCapability.cached != true) return;
    if (_watchChannel != null && _watchChannelAttempt == sharedAttempt) return;
    final previous = _watchChannel;
    if (previous != null) SupabaseService.client.removeChannel(previous);
    _watchChannelAttempt = sharedAttempt;
    final channel = SupabaseService.client.channel(
      "watch_sets_${sharedAttempt}_${DateTime.now().microsecondsSinceEpoch}",
    );
    channel.onPostgresChanges(
      event: PostgresChangeEvent.all,
      schema: "public",
      table: "watch_live_sets",
      filter: PostgresChangeFilter(type: PostgresChangeFilterType.eq, column: "attempt_id", value: sharedAttempt),
      callback: (payload) {
        final rec = payload.newRecord;
        if (rec.isNotEmpty) _applyRow(rec);
        _bumpRemote();
      },
    );
    _watchChannel = channel;
    channel.subscribe();
  }

  /// Push only fields this coach edited in this session before the attempt existed.
  Future<void> _pushCoachSessionSets() async {
    if (myRole == "client" || sharedAttempt.isEmpty || _coachPushedAttempt == sharedAttempt) return;
    _coachPushedAttempt = sharedAttempt;
    final edits = List<Map<String, dynamic>>.from(_coachSessionEdits);
    _coachSessionEdits.clear();
    for (final edit in edits) {
      unawaited(LiveLogOutbox.add({...edit, "attempt": sharedAttempt}));
    }
  }

  Future<void> _reload() async {
    try {
      final c = SupabaseService.client;
      var rowQuery = c.from("live_set_logs").select().eq("client_id", clientId).eq("log_date", date).eq("day_id", dayId);
      if (programId.isNotEmpty) rowQuery = rowQuery.eq("program_id", programId);
      final rows = await rowQuery;
      if (WatchSyncCapability.cached == true) _ensureAttemptsChannel();
      if (sharedAttempt.isEmpty && WatchSyncCapability.cached == true) {
        try {
          final found = await c.rpc("watch_open_attempt", params: {
            "p_client": clientId,
            "p_date": date,
            "p_day": dayId,
          });
          sharedAttempt = (found ?? "").toString();
        } catch (_) {}
      }
      if (sharedAttempt.isNotEmpty) {
        await LiveLogOutbox.stampAttempt(
          clientId: clientId,
          date: date,
          dayId: dayId,
          attemptId: sharedAttempt,
        );
        await _pushCoachSessionSets();
        _ensureWatchChannel();
      }
      if (sharedAttempt.isNotEmpty) {
        try {
          final shared = await c.from("watch_live_sets").select().eq("client_id", clientId).eq("log_date", date).eq("day_id", dayId).eq("attempt_id", sharedAttempt);
          for (final r in shared) {
            _applyRow(Map<String, dynamic>.from(r as Map));
          }
        } catch (_) {}
      }
      final noteRows = await c.from("live_log_notes").select().eq("client_id", clientId).eq("log_date", date).eq("day_id", dayId).order("created_at");
      if (_disposed) return;
      for (final r in rows) {
        _applyRow(r);
      }
      for (final r in noteRows) {
        _applyNote(r);
      }
      _bumpRemote();
      notesTick.value++;
    } catch (_) {
      // Offline: keep showing what we have; the poll / reconnect will retry.
    }
  }

  void _bumpRemote() {
    if (!_disposed) remoteTick.value++;
  }

  DateTime? _ts(Object? v) => v == null ? null : DateTime.tryParse(v.toString())?.toUtc();

  /// Apply the row the watch upsert stored. A newer unsynced local edit
  /// keeps its value. A conflict (`applied` false) replaces only the
  /// submitted field when that field was not edited after the send.
  void applyAuthoritative(Object row, Map<String, dynamic> op) {
    if (row is! Map) return;
    if ((op["client"] ?? clientId).toString() != clientId) return;
    if ((op["date"] ?? date).toString() != date) return;
    if ((op["day"] ?? dayId).toString() != dayId) return;
    if (programId.isNotEmpty && (op["program"] ?? programId).toString() != programId) return;
    final opAttempt = (op["attempt"] ?? "").toString();
    final expected = sharedAttempt.isNotEmpty ? sharedAttempt : attemptId;
    final mapped = Map<String, dynamic>.from(row);
    final canonical = WatchSyncRequests.canonicalAttemptId(mapped);
    final opMatches = opAttempt.isEmpty ||
        expected.isEmpty ||
        opAttempt == expected ||
        (canonical.isNotEmpty && (opAttempt == canonical || canonical == expected));
    if (!opMatches) return;
    if (canonical.isNotEmpty) sharedAttempt = canonical;
    mapped["exercise_name"] ??= op["exercise"];
    mapped["set_num"] ??= op["set"];
    mapped["attempt_id"] ??= canonical.isNotEmpty ? canonical : op["attempt"];
    _applyRow(mapped, submitted: op, conflict: mapped["applied"] == false);
    _bumpRemote();
  }

  @visibleForTesting
  void applyRemoteRow(Map<String, dynamic> row) => _applyRow(row);

  void _applyRow(Map<String, dynamic> r, {Map<String, dynamic>? submitted, bool conflict = false}) {
    final rowAttempt = (r["attempt_id"] ?? "").toString();
    final expected = sharedAttempt.isNotEmpty ? sharedAttempt : attemptId;
    if (expected.isNotEmpty && rowAttempt.isNotEmpty && rowAttempt != expected) return;
    // Before the migration every row is legacy, so an empty attempt still
    // belongs to this day. A different non-empty attempt is another workout.
    final k = key(r["exercise_name"].toString(), (r["set_num"] as num).toInt());
    final cur = sets.putIfAbsent(k, () => LiveSetValue());
    final rev = (r["revision"] as num?)?.toInt();
    if (rev != null && rev > cur.revision) cur.revision = rev;
    final submittedAt = _ts(submitted?["at"]);
    final submittedField = submitted?["field"]?.toString();
    bool accept(DateTime? localAt, DateTime serverAt, String field) {
      if (localAt != null && submittedAt != null && localAt.isAfter(submittedAt)) return false;
      if (localAt == null || serverAt.isAfter(localAt)) return true;
      return conflict && submittedField == field && (submittedAt == null || !localAt.isAfter(submittedAt));
    }
    final rAt = _ts(r["reps_at"]);
    if (rAt != null && accept(cur.repsAt, rAt, "reps")) {
      cur.reps = r["reps_cleared"] == true ? null : (r["reps"] as num?)?.toInt();
      cur.repsAt = rAt;
    }
    final wAt = _ts(r["weight_at"]);
    if (wAt != null && accept(cur.weightAt, wAt, "weight")) {
      cur.weight = r["weight_cleared"] == true ? null : (r["weight"] as num?)?.toDouble();
      cur.weightAt = wAt;
    }
    final tAt = _ts(r["time_at"]);
    if (tAt != null && accept(cur.timeAt, tAt, "time")) {
      cur.time = r["time_cleared"] == true ? null : r["time_text"]?.toString();
      cur.timeAt = tAt;
    }
    final dAt = _ts(r["distance_at"]);
    if (dAt != null && accept(cur.distanceAt, dAt, "distance")) {
      cur.distance = r["distance_cleared"] == true ? null : r["distance_text"]?.toString();
      cur.distanceAt = dAt;
    }
    final fsAt = _ts(r["first_side_reps_at"]);
    if (fsAt != null && accept(cur.firstSideRepsAt, fsAt, "firstSideReps")) {
      cur.firstSideReps = r["first_side_reps_cleared"] == true ? null : (r["first_side_reps"] as num?)?.toInt();
      cur.firstSideRepsAt = fsAt;
    }
    final osAt = _ts(r["other_side_reps_at"]);
    if (osAt != null && accept(cur.otherSideRepsAt, osAt, "otherSideReps")) {
      cur.otherSideReps = r["other_side_reps_cleared"] == true ? null : (r["other_side_reps"] as num?)?.toInt();
      cur.otherSideRepsAt = osAt;
    }
    final fwAt = _ts(r["first_side_weight_at"]);
    if (fwAt != null && accept(cur.firstSideWeightAt, fwAt, "firstSideWeight")) {
      cur.firstSideWeight = r["first_side_weight_cleared"] == true ? null : (r["first_side_weight"] as num?)?.toDouble();
      cur.firstSideWeightAt = fwAt;
    }
    final owAt = _ts(r["other_side_weight_at"]);
    if (owAt != null && accept(cur.otherSideWeightAt, owAt, "otherSideWeight")) {
      cur.otherSideWeight = r["other_side_weight_cleared"] == true ? null : (r["other_side_weight"] as num?)?.toDouble();
      cur.otherSideWeightAt = owAt;
    }
    final cAt = _ts(r["completed_at"]);
    if (cAt != null && accept(cur.completedAt, cAt, "completed")) {
      cur.completed = r["completed"] == true;
      cur.completedAt = cAt;
    }
  }

  void _applyNote(Map<String, dynamic> r) {
    final id = r["id"].toString();
    if (notes.any((n) => n.id == id)) return;
    notes.add(LiveNote(
      id: id,
      exercise: r["exercise_name"].toString(),
      authorId: r["author_id"].toString(),
      authorName: (r["author_name"] ?? "").toString(),
      authorRole: (r["author_role"] ?? "").toString(),
      body: r["body"].toString(),
      createdAt: _ts(r["created_at"]) ?? DateTime.now().toUtc(),
    ));
    notes.sort((a, b) => a.createdAt.compareTo(b.createdAt));
  }

  /// This device changed a field. Shown immediately, then synced (now, or as
  /// soon as the connection is back).
  void setField(String exercise, int setNum, String field, Object? value) {
    final now = DateTime.now().toUtc();
    final cur = sets.putIfAbsent(key(exercise, setNum), () => LiveSetValue());
    if (field == "reps") {
      cur.reps = (value as num?)?.toInt();
      cur.repsAt = now;
    } else if (field == "weight") {
      cur.weight = (value as num?)?.toDouble();
      cur.weightAt = now;
    } else if (field == "time") {
      if (sharedAttempt.isEmpty && attemptId.isEmpty) return;
      cur.time = value?.toString();
      cur.timeAt = now;
    } else if (field == "distance") {
      if (sharedAttempt.isEmpty && attemptId.isEmpty) return;
      cur.distance = value?.toString();
      cur.distanceAt = now;
    }
    final textField = field == "time" || field == "distance";
    final op = <String, dynamic>{
      "t": "set",
      "by": _me,
      "client": clientId,
      "date": date,
      "day": dayId,
      "program": programId,
      "exercise": exercise,
      "set": setNum,
      "field": field,
      "value": textField ? null : value,
      if (textField) "text": value,
      "at": now.toIso8601String(),
      if (sharedAttempt.isNotEmpty || attemptId.isNotEmpty) "attempt": sharedAttempt.isNotEmpty ? sharedAttempt : attemptId,
      if ((sharedAttempt.isNotEmpty || attemptId.isNotEmpty) && !WatchSyncCapability.confirmedOn && !WatchSyncCapability.confirmedOff)
        "awaitCapability": true,
    };
    if (myRole != "client" && sharedAttempt.isEmpty) {
      _coachSessionEdits.removeWhere((edit) =>
          edit["exercise"] == exercise && edit["set"] == setNum && edit["field"] == field);
      _coachSessionEdits.add(op);
    }
    unawaited(LiveLogOutbox.add(op));
  }

  /// Pull the server rows before a finish so the saved log uses the latest values.
  Future<void> reconcile() => _reload();

  void addNote(String exercise, String body) {
    final text = body.trim();
    if (text.isEmpty) return;
    final id = const Uuid().v4();
    final now = DateTime.now().toUtc();
    notes.add(LiveNote(
      id: id,
      exercise: exercise,
      authorId: _me,
      authorName: myName,
      authorRole: myRole,
      body: text,
      createdAt: now,
    ));
    notesTick.value++;
    unawaited(LiveLogOutbox.add({
      "t": "note",
      "id": id,
      "by": _me,
      "client": clientId,
      "date": date,
      "day": dayId,
      "exercise": exercise,
      "role": myRole,
      "name": myName,
      "body": text,
      "at": now.toIso8601String(),
    }));
  }

  void dispose() {
    _disposed = true;
    LiveLogOutbox.removeAuthoritativeListener(applyAuthoritative);
    _poll?.cancel();
    final c = _channel;
    if (c != null) SupabaseService.client.removeChannel(c);
    final watch = _watchChannel;
    if (watch != null) SupabaseService.client.removeChannel(watch);
    final attempts = _attemptsChannel;
    if (attempts != null) SupabaseService.client.removeChannel(attempts);
    remoteTick.dispose();
    notesTick.dispose();
  }
}

/// Which of a client's days have live activity today — used to show "Live
/// now" on the day list and to let a coach open a client who is working out
/// on their own.
class LiveActivity {
  LiveActivity._();

  /// Bumped when this phone starts or ends a live day, so the open screen
  /// re-reads without waiting on the realtime socket.
  static final ValueNotifier<int> revision = ValueNotifier(0);

  static void changed() => revision.value++;

  /// Rows touched in the last [within], newest first. [clientId] null = every
  /// client the signed-in staff member can read.
  static Future<List<Map<String, dynamic>>> recent({String? clientId, Duration within = const Duration(hours: 3)}) async {
    final since = DateTime.now().toUtc().subtract(within).toIso8601String();
    var q = SupabaseService.client.from("live_set_logs").select("client_id, log_date, day_id, updated_at, ended_at").gte("updated_at", since);
    if (clientId != null) q = q.eq("client_id", clientId);
    final rows = await q.order("updated_at", ascending: false).limit(200);
    // A workout that was saved or whose session was ended is over; it only
    // counts as live again if someone logs something after that.
    return rows.map((r) => r.cast<String, dynamic>()).where((r) {
      final ended = DateTime.tryParse(r["ended_at"]?.toString() ?? "");
      if (ended == null) return true;
      final updated = DateTime.tryParse(r["updated_at"]?.toString() ?? "");
      return updated != null && updated.isAfter(ended);
    }).toList();
  }

  /// The single open live day for one client, or null. Unfinished set logs
  /// are not consulted.
  static Future<String?> currentDay(String clientId) async {
    final map = await openDays(clientId: clientId);
    return map[clientId];
  }

  /// Open live-day rows, each with its newest set change in the last
  /// [liveDayIdleLimit], so callers can drop days nobody has touched.
  static Future<List<LiveDayRun>> openRuns({String? clientId}) async {
    var q = SupabaseService.client
        .from("live_day_runs")
        .select("client_id, log_date, day_id, started_role, started_at, ended_at")
        .isFilter("ended_at", null);
    if (clientId != null) q = q.eq("client_id", clientId);
    final rows = await q;
    if ((rows as List).isEmpty) return const [];

    // Newest set change per client / date / day, only as far back as the
    // idle limit: anything older can't keep a day live anyway.
    final latest = <String, DateTime>{};
    try {
      final since = DateTime.now().toUtc().subtract(liveDayIdleLimit).toIso8601String();
      var sq = SupabaseService.client
          .from("live_set_logs")
          .select("client_id, log_date, day_id, updated_at")
          .gte("updated_at", since);
      if (clientId != null) sq = sq.eq("client_id", clientId);
      final sets = await sq.order("updated_at", ascending: false).limit(500);
      for (final raw in sets as List) {
        final r = (raw as Map).cast<String, dynamic>();
        final at = DateTime.tryParse(r["updated_at"]?.toString() ?? "");
        if (at == null) continue;
        final k = "${r["client_id"]}|${r["log_date"]}|${r["day_id"]}";
        final have = latest[k];
        if (have == null || at.isAfter(have)) latest[k] = at;
      }
    } catch (_) {
      // Without set activity the start time alone decides.
    }

    final runs = <LiveDayRun>[];
    for (final raw in rows) {
      final row = (raw as Map).cast<String, dynamic>();
      final started = DateTime.tryParse(row["started_at"]?.toString() ?? "");
      final dayId = row["day_id"]?.toString() ?? "";
      final who = row["client_id"]?.toString() ?? "";
      if (started == null || dayId.isEmpty || who.isEmpty) continue;
      runs.add(LiveDayRun(
        clientId: who,
        dayId: dayId,
        startedAt: started,
        lastActivityAt: latest["$who|${row["log_date"]}|$dayId"],
        startedRole: row["started_role"]?.toString(),
      ));
    }
    return runs;
  }

  /// client id -> the one day that is live right now. A day with no set
  /// activity for [liveDayIdleLimit] is not live, even if its row is open.
  static Future<Map<String, String>> openDays({String? clientId}) async {
    final runs = await openRuns(clientId: clientId);
    return currentLiveDayByClient(runs, now: DateTime.now());
  }

  /// Closes every open live day except [keepDayId] on [keepDate]. The same
  /// day left open on an earlier date is closed too, so a client never has
  /// two open rows for one program day. Set logs stay writable. Matching
  /// start-of-day markers in live_set_logs are closed too; real set rows
  /// are not touched.
  static Future<List<String>> closeOtherDays(String clientId, {required String keepDayId, String? keepDate}) async {
    final now = DateTime.now().toUtc().toIso8601String();
    final kept = <String>[];
    // Watch sessions use the RPC so a day that still has an open attempt stays
    // open and the caller can keep showing it. Everyone else keeps the direct close.
    if (WatchSyncCapability.cached == true) {
      try {
        final result = await SupabaseService.client.rpc("watch_close_other_days", params: {
          "p_client": clientId,
          "p_keep_day": keepDayId,
          "p_keep_date": keepDate,
        });
        if (result is Map && result["kept"] is List) {
          for (final row in result["kept"] as List) {
            if (row is Map && (row["day_id"] ?? "").toString().isNotEmpty) {
              kept.add(row["day_id"].toString());
            }
          }
        }
        return kept;
      } catch (_) {
        // If the RPC is missing, fall through to the ordinary close.
      }
    }
    try {
      var q = SupabaseService.client
          .from("live_day_runs")
          .update({"ended_at": now})
          .eq("client_id", clientId)
          .isFilter("ended_at", null);
      q = keepDate == null
          ? q.neq("day_id", keepDayId)
          : q.or("day_id.neq.\"$keepDayId\",log_date.neq.$keepDate");
      await q;
    } catch (_) {}
    await closeOpenStartMarkers(clientId, now: now, keepDayId: keepDayId, keepDate: keepDate);
    return kept;
  }

  /// End / timeout. Closes the live marker only, not the workout log, and
  /// also closes leftover start-of-day marker rows so the client bar clears.
  static Future<void> closeAllDays(String clientId) async {
    var ended = false;
    try {
      await SupabaseService.client.rpc("end_open_live_days", params: {"p_client": clientId});
      ended = true;
    } catch (_) {}
    final now = DateTime.now().toUtc().toIso8601String();
    if (!ended) {
      try {
        await SupabaseService.client
            .from("live_day_runs")
            .update({"ended_at": now})
            .eq("client_id", clientId)
            .isFilter("ended_at", null);
      } catch (_) {}
    }
    // The live function may not close markers until the new migration is
    // applied, so the app always closes them here as well.
    await closeOpenStartMarkers(clientId, now: now);
  }

  /// Closes open `__day_started_coach__` / `__day_started_client__` rows.
  /// Real set logs and saved workouts are never updated.
  static Future<void> closeOpenStartMarkers(
    String clientId, {
    required String now,
    String? keepDayId,
    String? keepDate,
  }) async {
    try {
      var q = SupabaseService.client
          .from("live_set_logs")
          .update({"ended_at": now})
          .eq("client_id", clientId)
          .isFilter("ended_at", null)
          .inFilter("exercise_name", liveDayStartMarkers);
      if (keepDayId != null) {
        q = keepDate == null
            ? q.neq("day_id", keepDayId)
            : q.or("day_id.neq.\"$keepDayId\",log_date.neq.$keepDate");
      }
      await q;
    } catch (_) {}
  }

  /// Finishes one program day. A different day logged on the same date stays open.
  static Future<void> end(String clientId, String isoDate, {required String dayId}) async {
    final now = DateTime.now().toUtc().toIso8601String();
    try {
      await SupabaseService.client.rpc("end_live_logs", params: {
        "p_client": clientId,
        "p_date": isoDate,
        "p_day": dayId,
      });
    } catch (_) {
      try {
        await SupabaseService.client
            .from("live_set_logs")
            .update({"ended_at": now})
            .eq("client_id", clientId)
            .eq("log_date", isoDate)
            .eq("day_id", dayId);
      } catch (_) {}
    }
    try {
      await SupabaseService.client
          .from("live_day_runs")
          .update({"ended_at": now})
          .eq("client_id", clientId)
          .eq("log_date", isoDate)
          .eq("day_id", dayId);
    } catch (_) {}
  }

  static RealtimeChannel watch({String? clientId, required void Function() onChange}) {
    final ch = SupabaseService.client.channel("live_activity_${clientId ?? "all"}_${DateTime.now().microsecondsSinceEpoch}");
    ch.onPostgresChanges(
      event: PostgresChangeEvent.all,
      schema: "public",
      table: "live_set_logs",
      filter: clientId == null ? null : PostgresChangeFilter(type: PostgresChangeFilterType.eq, column: "client_id", value: clientId),
      callback: (_) => onChange(),
    );
    ch.onPostgresChanges(
      event: PostgresChangeEvent.all,
      schema: "public",
      table: "live_day_runs",
      filter: clientId == null ? null : PostgresChangeFilter(type: PostgresChangeFilterType.eq, column: "client_id", value: clientId),
      callback: (_) => onChange(),
    );
    ch.subscribe();
    return ch;
  }
}
