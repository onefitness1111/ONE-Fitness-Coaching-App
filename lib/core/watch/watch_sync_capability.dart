import "package:shared_preferences/shared_preferences.dart";
import "../supabase/supabase_service.dart";

/// Watch sharing stays off until the staged migration is actually present.
/// The answer is re-checked once per launch. A cached true is never permanent.
class WatchSyncCapability {
  WatchSyncCapability._();
  static const _key = "watch_sync_capability_v1";
  static bool? _ready;
  static bool _probedThisLaunch = false;

  static bool? get cached => _ready;

  static Future<void> loadCache() async {
    if (_ready != null) return;
    final prefs = await SharedPreferences.getInstance();
    if (prefs.containsKey(_key)) _ready = prefs.getBool(_key);
  }

  static Future<bool> probe() async {
    if (_probedThisLaunch && _ready != null) return _ready!;
    return reprobe();
  }

  static Future<bool> reprobe() async {
    _probedThisLaunch = true;
    if (!SupabaseService.isReady) return false;
    try {
      final value = await SupabaseService.client.rpc("watch_sync_capability");
      _ready = value == true;
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_key, _ready!);
    } catch (error) {
      final missing = error.toString().contains("PGRST202") ||
          error.toString().contains("Could not find the function") ||
          error.toString().contains("42501");
      if (missing) {
        _ready = false;
        final prefs = await SharedPreferences.getInstance();
        await prefs.setBool(_key, false);
        return false;
      }
      // Uncertain capability fails closed. A cached true must not keep writes open.
      _ready = false;
      return false;
    }
    return _ready!;
  }

  static Future<void> whenReady(Future<void> Function() action) async {
    if (await probe()) await action();
  }
}
