import 'dart:io';

import 'package:path/path.dart' as p;

import 'paths.dart';

/// Small settings files: `<app support>/<name>.json`.
Future<File> _file(String name) async => File(p.join((await AppPaths.get()).root, '$name.json'));

Future<String?> readKv(String name) async {
  final f = await _file(name);
  return f.existsSync() ? f.readAsString() : null;
}

Future<void> writeKv(String name, String json) async {
  final f = await _file(name);
  await f.parent.create(recursive: true);
  await f.writeAsString(json);
}
