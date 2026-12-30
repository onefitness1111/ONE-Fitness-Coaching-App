import "package:shared_preferences/shared_preferences.dart";
import "../supabase/supabase_service.dart";

/// Watch sharing stays off until the staged migration is actually present.
/// A network failure is unknown, not off. Only a confirmed false answer, or a
/// missing function, turns the capability off.
class WatchSyncCapability {
  WatchSyncCapability._();
  static const _key = "watch_sync_capability_v1";
  static bool? _ready;
  static bool _unknown = false;
  static bool _probedThisLaunch = false;

  /// Last confirmed answer. Null means never confirmed.
  static bool? get cached => _ready;

  /// True when the latest probe could not reach the server.
  static bool get unknown => _unknown;

  /// Confirmed off. Unknown is not off.
  static bool get confirmedOff => !_unknown && _ready == false;

  static Future<void> loadCache() async {
    if (_ready != null) return;
    final prefs = await SharedPreferences.getInstance();
    if (prefs.containsKey(_key)) _ready = prefs.getBool(_key);
  }

  static Future<bool> probe() async {
    if (_probedThisLaunch && _ready != null && !_unknown) return _ready!;
    return reprobe();
  }

  static Future<bool> reprobe() async {
    _probedThisLaunch = true;
    if (!SupabaseService.isReady) {
      _unknown = true;
      return _ready == true;
    }
    try {
      final value = await SupabaseService.client.rpc("watch_sync_capability");
      _ready = value == true;
      _unknown = false;
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_key, _ready!);
    } catch (error) {
      final missing = error.toString().contains("PGRST202") ||
          error.toString().contains("Could not find the function");
      if (missing) {
        _ready = false;
        _unknown = false;
        final prefs = await SharedPreferences.getInstance();
        await prefs.setBool(_key, false);
        return false;
      }
      // Network or an unexpected error: leave the last confirmed answer.
      _unknown = true;
      return _ready == true;
    }
    return _ready!;
  }

  static Future<void> whenReady(Future<void> Function() action) async {
    if (await probe()) await action();
  }

  static void resetForTest() {
    _ready = null;
    _unknown = false;
    _probedThisLaunch = false;
  }
}
