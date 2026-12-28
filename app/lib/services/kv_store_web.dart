import 'package:web/web.dart' as web;

/// Small settings in the browser's localStorage.
Future<String?> readKv(String name) async {
  try {
    return web.window.localStorage.getItem('romrunner.$name');
  } catch (_) {
    return null;
  }
}

Future<void> writeKv(String name, String json) async {
  try {
    web.window.localStorage.setItem('romrunner.$name', json);
  } catch (_) {}
}
