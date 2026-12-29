import "package:web/web.dart" as web;

void replaceBrowserPath(String path) {
  final current = web.window.location.pathname;
  if (current == path) return;
  web.window.history.replaceState(null, "", path);
}

String currentBrowserPath() => web.window.location.pathname;

String? readSessionValue(String key) => web.window.sessionStorage.getItem(key);

void writeSessionValue(String key, String value) {
  if (value.isEmpty) {
    web.window.sessionStorage.removeItem(key);
  } else {
    web.window.sessionStorage.setItem(key, value);
  }
}
