import "package:shared_preferences/shared_preferences.dart";
import "../supabase/supabase_service.dart";

/// Watch sharing stays off until the staged migration is actually present.
/// The last confirmed answer is stored per user. A network failure is unknown,
/// not off.
class WatchSyncCapability {
  WatchSyncCapability._();
  static const _prefix = "watch_sync_capability_v2_";
  static bool? _ready;
  static bool _unknown = false;
  static bool _probedThisLaunch = false;
  static String _user = "";

  static bool? get cached => _ready;
  static bool get unknown => _unknown;
  static bool get confirmedOff => !_unknown && _ready == false;
  static bool get confirmedOn => !_unknown && _ready == true;

  static String _userId() {
    if (!SupabaseService.isReady) return "";
    return SupabaseService.currentUser?.id ?? "";
  }

  static String _key(String user) => "$_prefix$user";

  static Future<void> loadCache() async {
    final user = _userId();
    if (_ready != null && _user == user) return;
    _user = user;
    _ready = null;
    if (user.isEmpty) return;
    final prefs = await SharedPreferences.getInstance();
    final key = _key(user);
    if (prefs.containsKey(key)) _ready = prefs.getBool(key);
  }

  static Future<bool> probe() async {
    if (_probedThisLaunch && _ready != null && !_unknown) return _ready!;
    return reprobe();
  }

  static Future<bool> reprobe() async {
    _probedThisLaunch = true;
    await loadCache();
    if (!SupabaseService.isReady) {
      _unknown = true;
      return _ready == true;
    }
    try {
      final value = await SupabaseService.client.rpc("watch_sync_capability");
      _ready = value == true;
      _unknown = false;
      final user = _userId();
      if (user.isNotEmpty) {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setBool(_key(user), _ready!);
      }
    } catch (error) {
      final missing = error.toString().contains("PGRST202") ||
          error.toString().contains("Could not find the function");
      if (missing) {
        _ready = false;
        _unknown = false;
        final user = _userId();
        if (user.isNotEmpty) {
          final prefs = await SharedPreferences.getInstance();
          await prefs.setBool(_key(user), false);
        }
        return false;
      }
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
    _user = "";
  }
}
