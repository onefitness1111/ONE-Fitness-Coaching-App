import "package:shared_preferences/shared_preferences.dart";
import "../supabase/supabase_service.dart";

/// Watch sharing stays off until the staged migration is actually present.
/// Ordinary live logging does not probe. The result is cached.
class WatchSyncCapability {
  WatchSyncCapability._();
  static const _key = "watch_sync_capability_v1";
  static bool? _ready;

  /// Cached answer only. Null means nobody has probed yet.
  static bool? get cached => _ready;

  static Future<void> loadCache() async {
    if (_ready != null) return;
    final prefs = await SharedPreferences.getInstance();
    if (prefs.containsKey(_key)) _ready = prefs.getBool(_key);
  }

  /// Probe once, then reuse the cached answer. A network failure leaves the
  /// previous cache alone and does not turn sharing on.
  static Future<bool> probe() async {
    await loadCache();
    if (_ready != null) return _ready!;
    if (!SupabaseService.isReady) return false;
    try {
      final value = await SupabaseService.client.rpc("watch_sync_capability");
      _ready = value == true;
      if (_ready == true) {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setBool(_key, true);
      }
    } catch (error) {
      final missing = error.toString().contains("PGRST202") ||
          error.toString().contains("Could not find the function");
      if (missing) {
        _ready = false;
        return false;
      }
      // A network or other error does not disable sharing.
      return false;
    }
    return _ready!;
  }

  static Future<void> whenReady(Future<void> Function() action) async {
    if (await probe()) await action();
  }
}
