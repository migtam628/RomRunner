import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import '../models/console.dart';
import '../models/game.dart';
import 'library.dart';
import 'disc_sniffer.dart';
import 'external_support.dart';
import 'paths.dart';

GameLibrary createLibrary() => NativeLibrary();

/// ROMs live in `<app support>/roms/<console>/`. Importing copies files there,
/// so the library is just a folder scan (no database to get out of sync).
class NativeLibrary implements GameLibrary {
  @override
  Future<List<Game>> load() async {
    final paths = await AppPaths.get();
    final games = <Game>[];
    for (final c in Console.builtIn) {
      final dir = Directory(paths.romsFor(c));
      if (!dir.existsSync()) continue;
      final files = dir.listSync().whereType<File>().toList();
      final hasSheet = files.any((f) => const {'.cue', '.ccd', '.m3u'}.contains(p.extension(f.path).toLowerCase()));
      for (final f in files) {
        final ext = p.extension(f.path).replaceFirst('.', '').toLowerCase();
        final name = p.basename(f.path);
        if (!(c.accepts(ext) || Console.ambiguous.contains(ext))) continue;
        if (hasSheet && Console.companions.contains(ext)) continue; // tracks of a cue sheet
        if (c == Console.arcade && arcadeBiosSets.contains(p.basenameWithoutExtension(name).toLowerCase())) continue;
        games.add(Game(title: Game.titleFromFile(name), console: c, fileName: name, path: f.path));
      }
    }
    games.addAll(await ExternalSupport.instance.linkedGames());
    final seen = {for (final g in games) g.path};
    for (final folder in await folders()) {
      for (final g in await _scanFolder(folder)) {
        if (seen.add(g.path)) games.add(g);
      }
    }
    games.sort((a, b) => a.title.toLowerCase().compareTo(b.title.toLowerCase()));
    return games;
  }

  @override
  Future<Game> addDownloaded(String fileName, Console console, Uint8List bytes) async {
    final paths = await AppPaths.get();
    final name = p.basename(fileName);
    final dest = File(p.join(paths.romsFor(console), name));
    await dest.parent.create(recursive: true);
    await dest.writeAsBytes(bytes, flush: true);
    return Game(title: Game.titleFromFile(name), console: console, fileName: name, path: dest.path);
  }

  @override
  Future<ImportResult> importFiles(ConsoleResolver resolve) async {
    final picked = await FilePicker.pickFiles(type: FileType.any);
    if (picked.isEmpty) return const ImportResult();
    final paths = await AppPaths.get();
    final added = <Game>[];

    // name -> writer that copies the file into place. Zips are unpacked so
    // their contents are classified like any other file; everything else is
    // streamed so large disc images never sit in memory.
    final writers = <String, Future<void> Function(File dest)>{};
    final originals = <String, String>{}; // name -> picked path (not for zip contents)
    for (final f in picked) {
      if (p.extension(f.name).toLowerCase() == '.zip') {
        final bytes = await f.readAsBytes();
        final archive = ZipDecoder().decodeBytes(bytes);
        final entries = archive.files.where((e) => e.isFile).toList();
        // A zip holding a ROM we recognise is just packaging: unpack it.
        // Otherwise it's probably an arcade romset, which must stay zipped.
        final holdsRom = entries.any((e) => Console.fromExtension(_extOf(e.name)) != null);
        if (holdsRom) {
          for (final entry in entries) {
            writers[p.basename(entry.name)] = (dest) => dest.writeAsBytes(entry.content as List<int>, flush: true);
          }
        } else {
          if (f.path != null) originals[f.name] = f.path!;
          writers[f.name] = (dest) => dest.writeAsBytes(bytes, flush: true);
        }
      } else {
        if (f.path != null) originals[f.name] = f.path!;
        writers[f.name] = (dest) async {
          final sink = dest.openWrite();
          await sink.addStream(f.readAsByteStream());
          await sink.close();
        };
      }
    }

    final bios = <String>[];
    for (final name in writers.keys.where(biosPattern.hasMatch).toList()) {
      await writers.remove(name)!(File(p.join(paths.system, name)));
      bios.add(name);
    }

    final classified = await classifyFiles(writers.keys.toList(), resolve, paths: originals, sniff: sniffDisc);
    final notes = <String>[];

    // Systems played in another emulator: link the files where they are,
    // never copy them (PS2/Switch/Xbox games are many GB).
    final external = {for (final e in classified.entries) if (e.value.launchesExternally) e.key: e.value};
    classified.removeWhere((name, c) => c.launchesExternally);
    if (external.isNotEmpty) {
      final ext = ExternalSupport.instance;
      final unsupported = {for (final c in external.values) if (!ext.supports(c)) c};
      for (final c in unsupported) {
        notes.add(ext.unsupportedReason(c));
      }
      final linkable = {
        for (final MapEntry(key: n, value: c) in external.entries)
          if (ext.supports(c) && originals[n] != null) originals[n]!: c,
      };
      if (Platform.isAndroid && external.values.any(ext.supports)) {
        notes.add('Large games aren\'t copied: use Settings → Add games without copying');
      } else if (linkable.isNotEmpty) {
        added.addAll(await ext.linkFiles(linkable));
      }
    }

    for (final MapEntry(key: name, value: console) in classified.entries) {
      final dest = File(p.join(paths.romsFor(console), name));
      await writers[name]!(dest);
      final ext = p.extension(name).replaceFirst('.', '').toLowerCase();
      final isTrack = Console.companions.contains(ext) && classified.keys.any((n) => const {'cue', 'ccd', 'm3u'}.contains(_extOf(n)));
      if (!isTrack) {
        added.add(Game(title: Game.titleFromFile(name), console: console, fileName: name, path: dest.path));
      }
    }
    await FilePicker.clearTemporaryFiles();
    return ImportResult(games: added, bios: bios, notes: notes);
  }

  @override
  Future<void> remove(Game game) async {
    if (game.folder != null) return; // lives in a linked folder; never delete the user's file
    if (game.console.launchesExternally) return ExternalSupport.instance.forget(game); // never delete the user's file
    final path = game.path;
    if (path == null) return;
    final file = File(path);
    // Also remove cue-sheet track files ("Game.bin", "Game (Track 2).bin").
    final base = p.basenameWithoutExtension(path);
    for (final f in file.parent.listSync().whereType<File>()) {
      final other = p.basenameWithoutExtension(f.path);
      if (other == base || other.startsWith('$base (Track')) f.deleteSync();
    }
  }

  // ---- linked folders: <app support>/folders.json ----

  static const _storage = MethodChannel('romrunner/storage');

  @override
  bool get supportsFolders => !Platform.isIOS;

  @override
  bool get foldersAreLinked => true;

  Future<File> _foldersFile() async => File(p.join((await AppPaths.get()).root, 'folders.json'));

  @override
  Future<List<String>> folders() async {
    try {
      final f = await _foldersFile();
      if (!f.existsSync()) return [];
      final list = (jsonDecode(await f.readAsString()) as Map)['folders'] as List;
      return list.whereType<String>().toList();
    } catch (_) {
      return [];
    }
  }

  Future<void> _saveFolders(List<String> list) async =>
      (await _foldersFile()).writeAsString(jsonEncode({'folders': list}));

  @override
  Future<void> removeFolder(String path) async => _saveFolders((await folders())..remove(path));

  /// Android 11+: reading game files in place needs "All files access";
  /// older Android needs the storage permission.
  Future<String?> _ensureAndroidAccess() async {
    if (!Platform.isAndroid) return null;
    if (await _storage.invokeMethod<bool>('hasAccess') == true) return null;
    final granted = await _storage.invokeMethod<bool>('requestAccess') ?? false;
    return granted ? null : 'RomRunner needs "All files access" to read games from a folder.';
  }

  @override
  Future<FolderResult> addFolder({required Future<String?> Function() askPath}) async {
    final denied = await _ensureAndroidAccess();
    if (denied != null) return FolderResult(error: denied);
    String? path;
    try {
      path = await FilePicker.getDirectoryPath(dialogTitle: 'Choose a folder of games');
    } catch (_) {
      // No folder picker on this device (common on Fire TV): ask for a path.
      path = await askPath();
    }
    if (path == null || path.isEmpty) return const FolderResult();
    if (!Directory(path).existsSync()) return FolderResult(error: 'Can\'t open $path');
    final scan = await _scanPaths(path);
    final list = await folders();
    if (!list.contains(path)) await _saveFolders([...list, path]);
    return FolderResult(folder: path, found: scan.games.length, skipped: scan.skipped);
  }

  static const _maxFiles = 50000;

  static String _extOf(String name) => p.extension(name).replaceFirst('.', '').toLowerCase();

  /// PS3 games are folders (PS3_GAME/USRDIR/EBOOT.BIN), not files.
  final _ps3Eboot = RegExp(r'[/\\]PS3_GAME[/\\]USRDIR[/\\]EBOOT\.BIN$', caseSensitive: false);

  Future<FolderScan> _scanPaths(String root) async {
    final paths = <String>[];
    try {
      await for (final e in Directory(root).list(recursive: true, followLinks: false).handleError((_) {})) {
        if (e is! File) continue;
        // Skip hidden folders like .Trash or .git.
        final rel = p.relative(e.path, from: root);
        if (p.split(rel).any((s) => s.startsWith('.'))) continue;
        paths.add(e.path);
        if (paths.length >= _maxFiles) break;
      }
    } catch (_) {
      // Folder vanished or became unreadable; show what we got.
    }
    // Pull out PS3 game folders first; nothing inside them is a separate game.
    final ps3Roots = <String>{
      for (final f in paths)
        if (_ps3Eboot.hasMatch(f)) p.dirname(p.dirname(p.dirname(f))),
    };
    if (ps3Roots.isNotEmpty) {
      paths.removeWhere((f) => ps3Roots.any((r) => p.isWithin(r, f)));
    }
    final scan = await classifyFolderPaths(paths, sniff: sniffDisc);
    return FolderScan({...scan.games, for (final r in ps3Roots) r: Console.ps3}, scan.skipped);
  }

  Future<List<Game>> _scanFolder(String root) async {
    if (!Directory(root).existsSync()) return [];
    final scan = await _scanPaths(root);
    return [
      for (final MapEntry(key: path, value: console) in scan.games.entries)
        Game(title: Game.titleFromFile(p.basename(path)), console: console, fileName: p.basename(path), path: path, folder: root),
    ];
  }

  @override
  Future<String> describeStorage() async {
    final paths = await AppPaths.get();
    return 'ROMs: ${paths.roms}\n'
        'BIOS (system): ${paths.system}\n'
        'Battery saves: ${paths.saves}\n'
        'Save states: ${paths.states}\n'
        'Downloaded cores: ${paths.cores}';
  }
}
