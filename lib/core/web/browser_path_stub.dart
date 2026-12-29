void replaceBrowserPath(String path) {}

String currentBrowserPath() => "/";

final Map<String, String> _sessionMemory = {};

String? readSessionValue(String key) => _sessionMemory[key];

void writeSessionValue(String key, String value) {
  if (value.isEmpty) {
    _sessionMemory.remove(key);
  } else {
    _sessionMemory[key] = value;
  }
}
