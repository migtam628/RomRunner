import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart' show rootBundle;
import 'package:http/http.dart' as http;

import '../models/console.dart';
import 'library.dart' show consoleFromFolderName;
import 'kv_store_native.dart' if (dart.library.js_interop) 'kv_store_web.dart' as kv;

/// A game that can be downloaded into the library: from the homebrew
/// catalog, or from the player's own server.
class CatalogGame {
  const CatalogGame({
    required this.id,
    required this.title,
    required this.console,
    required this.file,
    required this.url,
    this.developer = '',
    this.year = '',
    this.license,
    this.assetLicense,
    this.description = '',
    this.tags = const [],
    this.screenshot,
    this.page,
    this.source,
    this.size,
    this.from,
    this.auth,
  });

  final String id;
  final String title;
  final Console console;

  /// File name it's saved as.
  final String file;
  final String url;
  final String developer;
  final String year;

  /// SPDX id of the game's license (null for the player's own files).
  final String? license;
  final String? assetLicense;
  final String description;
  final List<String> tags;
  final String? screenshot;

  /// Where to read more, and the source code.
  final String? page;
  final String? source;
  final int? size;

  /// Where the catalog found it ("Homebrew Hub", "GitHub", a server's name).
  final String? from;

  /// Authorization header for a game on the player's own server.
  final String? auth;

  CatalogGame withServer(String server, String? authorization) => CatalogGame(
        id: '$server|$url', title: title, console: console, file: file, url: url, developer: developer,
        year: year, license: license, assetLicense: assetLicense, description: description, tags: tags,
        screenshot: screenshot, page: page, source: source, size: size, from: server, auth: authorization);

  /// The name the file has in the library.
  String get fileName => file.split('/').last;

  /// Catalog games are saved under their title ("Libbet and the Magic
  /// Floor.gb" rather than "libbet.gb") so the library shows the real name.
  String libraryName(String downloaded) {
    if (license == null) return downloaded;
    final ext = downloaded.contains('.') ? downloaded.split('.').last : '';
    final safe = title.replaceAll(RegExp(r'[\\/:*?"<>|]'), '').trim();
    return safe.isEmpty || ext.isEmpty ? downloaded : '$safe.$ext';
  }

  static Console? consoleFor(String? s) => switch (s) {
        'gb' || 'gbc' => Console.gb,
        'gba' => Console.gba,
        'nes' => Console.nes,
        null => null,
        // Enum identifiers: snes, genesis, pce, a2600, nds, lynx, ...
        _ => Console.values.where((c) => c.toString().split('.').last == s).firstOrNull,
      };

  static CatalogGame? fromJson(Map<String, dynamic> j) {
    final url = j['url'] as String?;
    final file = (j['file'] as String?) ?? (url == null ? null : Uri.decodeComponent(Uri.parse(url).pathSegments.last));
    if (url == null || file == null) return null;
    final console = consoleFor(j['system'] as String?) ?? Console.fromExtension(file.split('.').last.toLowerCase());
    if (console == null) return null;
    return CatalogGame(
      id: (j['id'] as String?) ?? url,
      title: (j['title'] as String?) ?? _titleFromFile(file),
      console: console,
      file: file,
      url: url,
      developer: j['developer'] as String? ?? '',
      year: j['year'] as String? ?? '',
      license: j['license'] as String?,
      assetLicense: j['assetLicense'] as String?,
      description: j['description'] as String? ?? '',
      tags: (j['tags'] as List?)?.cast<String>() ?? const [],
      screenshot: j['screenshot'] as String?,
      page: j['page'] as String?,
      source: j['source'] as String?,
      size: (j['size'] as num?)?.toInt(),
      from: j['from'] as String?,
    );
  }

  static String _titleFromFile(String f) {
    final base = f.split('/').last;
    final dot = base.lastIndexOf('.');
    return (dot > 0 ? base.substring(0, dot) : base).replaceAll(RegExp(r'[_]+'), ' ').trim();
  }
}

class FreeGamesException implements Exception {
  FreeGamesException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// The Free Games tab: a catalog of homebrew whose authors allow it to be
/// shared (from Homebrew Hub, see tool/build_catalog.py), and the player's
/// own server of games they dumped themselves.
class FreeGames {
  FreeGames({http.Client? client}) : _client = client ?? http.Client();
  static final instance = FreeGames();

  final http.Client _client;

  /// The catalog in the repo, so new titles arrive without an app update.
  static const remoteCatalog =
      'https://raw.githubusercontent.com/migtam628/RomRunner/main/app/assets/catalog/homebrew.json';

  List<CatalogGame>? _catalog;

  /// Newest catalog from GitHub, or the copy bundled with the app.
  Future<List<CatalogGame>> catalog({bool refresh = false}) async {
    if (_catalog != null && !refresh) return _catalog!;
    String? raw;
    try {
      final res = await _client.get(Uri.parse(remoteCatalog)).timeout(const Duration(seconds: 8));
      if (res.statusCode == 200) raw = utf8.decode(res.bodyBytes);
    } catch (_) {}
    try {
      _catalog = parseCatalog(raw ?? await rootBundle.loadString('assets/catalog/homebrew.json'));
    } catch (_) {
      _catalog = parseCatalog(await rootBundle.loadString('assets/catalog/homebrew.json'));
    }
    return _catalog!;
  }

  static List<CatalogGame> parseCatalog(String raw) {
    final j = jsonDecode(raw);
    final list = j is Map ? (j['games'] as List? ?? const []) : (j as List);
    return [
      for (final e in list.whereType<Map>()) ?CatalogGame.fromJson(e.cast<String, dynamic>()),
    ];
  }

  // ---- My servers ----

  /// The player's own servers (Mac, NAS, VPS...).
  Future<List<GameServer>> servers() async {
    try {
      final raw = await kv.readKv('free_games');
      if (raw == null) return [];
      final j = jsonDecode(raw) as Map;
      final list = j['servers'] as List?;
      if (list != null) return [for (final e in list.whereType<Map>()) GameServer.fromJson(e.cast<String, dynamic>())];
      // Before multiple servers: one address.
      final one = j['server'] as String?;
      return one == null || one.isEmpty ? [] : [GameServer.fromAddress(one)];
    } catch (_) {
      return [];
    }
  }

  Future<void> saveServers(List<GameServer> list) =>
      kv.writeKv('free_games', jsonEncode({'servers': [for (final s in list) s.toJson()]}));

  /// Games on [server], each tagged with the server's name and login.
  Future<List<CatalogGame>> browse(GameServer server) async {
    final games = await browseServer(server.typed);
    final root = normalizeServer(server.typed);
    final auth = _auth(root)['authorization'];
    return [for (final g in games) g.withServer(server.name, auth)];
  }

  static Uri normalizeServer(String typed) {
    var t = typed.trim();
    if (!t.contains('://')) {
      final local = RegExp(r'^(localhost|127\.|10\.|192\.168\.|172\.(1[6-9]|2\d|3[01])\.|[\w-]+\.local\b)').hasMatch(t);
      t = '${local ? 'http' : 'https'}://$t';
    }
    var u = Uri.parse(t);
    if (!u.path.endsWith('/') && !u.path.endsWith('.json')) u = u.replace(path: '${u.path}/');
    return u;
  }

  Map<String, String> _auth(Uri u) => u.userInfo.isEmpty
      ? const {}
      : {'authorization': 'Basic ${base64Encode(utf8.encode(Uri.decodeComponent(u.userInfo)))}'};

  Uri _withoutUser(Uri u) => u.userInfo.isEmpty ? u : u.replace(userInfo: '');

  /// Games on the server: its index.json (tool/make_index.py) when there
  /// is one, otherwise the folder listing, with subfolders one level down
  /// and their names used to tell ambiguous files apart (e.g. "PS1/").
  Future<List<CatalogGame>> browseServer(String typed) async {
    var root = normalizeServer(typed);
    final headers = _auth(root);
    String? text;
    if (root.path.endsWith('/')) {
      // A folder made with make_index.py has an index.json.
      try {
        final idx = utf8.decode(await _get(_withoutUser(root).resolve('index.json'), headers), allowMalformed: true);
        if (idx.trimLeft().startsWith('{') || idx.trimLeft().startsWith('[')) {
          text = idx;
          root = root.resolve('index.json');
        }
      } on FreeGamesException catch (e) {
        if (e.message.contains('login')) rethrow;
      }
    }
    text ??= utf8.decode(await _get(_withoutUser(root), headers), allowMalformed: true);
    if (text.trimLeft().startsWith('{') || text.trimLeft().startsWith('[')) {
      final base = _withoutUser(root);
      return [
        for (final g in parseCatalog(text))
          if (g.console.playsHere)
            CatalogGame(
              id: base.resolve(g.url).toString(), title: g.title, console: g.console, file: g.file,
              url: base.resolve(g.url).toString(), developer: g.developer, year: g.year, license: g.license,
              description: g.description, screenshot: g.screenshot, size: g.size),
      ];
    }
    final games = <CatalogGame>[];
    final folders = <Uri>[];
    for (final link in parseListing(text, _withoutUser(root))) {
      if (link.path.endsWith('/')) {
        if (link.path.length > root.path.length && link.path.startsWith(root.path)) folders.add(link);
        continue;
      }
      final g = _gameFor(link, folder: null);
      if (g != null) games.add(g);
    }
    for (final f in folders.take(40)) {
      try {
        final sub = utf8.decode(await _get(f, headers), allowMalformed: true);
        final folderName = Uri.decodeComponent(f.pathSegments.where((s) => s.isNotEmpty).last);
        for (final link in parseListing(sub, f)) {
          if (link.path.endsWith('/')) continue;
          final g = _gameFor(link, folder: folderName);
          if (g != null) games.add(g);
        }
      } catch (_) {}
    }
    games.sort((a, b) => a.title.toLowerCase().compareTo(b.title.toLowerCase()));
    return games;
  }

  CatalogGame? _gameFor(Uri link, {String? folder}) {
    final name = Uri.decodeComponent(link.pathSegments.isEmpty ? '' : link.pathSegments.last);
    final ext = name.contains('.') ? name.split('.').last.toLowerCase() : '';
    Console? c;
    if (folder != null) {
      final hinted = consoleFromFolderName('$folder/$name');
      if (hinted != null && (hinted.accepts(ext) || ext == 'zip')) c = hinted;
    }
    c ??= Console.fromExtension(ext);
    if (c == null || !c.playsHere) return null;
    return CatalogGame(id: link.toString(), title: CatalogGame._titleFromFile(name), console: c, file: name, url: link.toString());
  }

  /// Links in an HTML folder listing, resolved against [base]. Parent links
  /// and sort links ("?C=N;O=D") are dropped.
  static List<Uri> parseListing(String html, Uri base) {
    final out = <Uri>[];
    final seen = <String>{};
    for (final m in RegExp(r'''href\s*=\s*["']([^"'#]+)["']''', caseSensitive: false).allMatches(html)) {
      final href = m.group(1)!.trim();
      if (href.isEmpty || href.startsWith('?') || href.startsWith('mailto:') || href == '../' || href == '/') continue;
      final u = base.resolve(href);
      if (u.host != base.host || u.path.length < base.path.length && u.path.endsWith('/')) continue;
      final clean = Uri.parse(u.toString().split('?').first);
      if (seen.add(clean.toString())) out.add(clean);
    }
    return out;
  }

  Future<Uint8List> _get(Uri u, Map<String, String> headers) async {
    final http.Response res;
    try {
      res = await _client.get(u, headers: headers).timeout(const Duration(seconds: 20));
    } on TimeoutException {
      throw FreeGamesException('${u.host} didn\'t answer. Check the address, and that this device can reach it.');
    } catch (_) {
      throw FreeGamesException('Couldn\'t connect to ${u.host}. Check the address, and that this device can reach it.'
          '${kIsWeb ? ' In a browser the server also has to allow cross-origin requests (CORS); the RomRunner app doesn\'t need that.' : ''}');
    }
    if (res.statusCode == 401 || res.statusCode == 403) {
      throw FreeGamesException('${u.host} asked for a login. Use https://user:password@${u.host}${u.path}');
    }
    if (res.statusCode != 200) throw FreeGamesException('${u.host} answered HTTP ${res.statusCode} for ${u.path}.');
    return res.bodyBytes;
  }

  // ---- Downloading ----

  /// Downloads [g], unpacking a zip that holds a ROM. Returns the file name
  /// and bytes to add to the library.
  Future<(String, Uint8List)> download(CatalogGame g, {void Function(double)? onProgress}) async {
    final uri = Uri.parse(g.url);
    final bytes = BytesBuilder(copy: false);
    var total = g.size ?? 0;
    // A dropped connection (phones switching networks, a sleeping Wi-Fi)
    // resumes where it stopped when the server supports ranges (RomRunner
    // Server, nginx, Caddy, python http.server all do).
    for (var attempt = 0;; attempt++) {
      final req = http.Request('GET', _withoutUser(uri))..headers.addAll(_auth(uri));
      if (g.auth != null) req.headers['authorization'] = g.auth!;
      if (bytes.length > 0) req.headers['range'] = 'bytes=${bytes.length}-';
      try {
        final res = await _client.send(req).timeout(const Duration(seconds: 30));
        if (res.statusCode == 401) throw FreeGamesException('The server wants a login. Check the user name and password.');
        if (res.statusCode == 206 && bytes.length > 0) {
          final start = RegExp(r'bytes (\d+)-').firstMatch(res.headers['content-range'] ?? '')?.group(1);
          if (start != '${bytes.length}') throw const _Restart();
        } else if (res.statusCode == 200) {
          if (bytes.length > 0) bytes.clear(); // the server ignored the range: start over
          total = res.contentLength ?? total;
        } else {
          throw FreeGamesException('Download failed (HTTP ${res.statusCode}).');
        }
        await for (final chunk in res.stream.timeout(const Duration(seconds: 45))) {
          bytes.add(chunk);
          if (total > 0) onProgress?.call((bytes.length / total).clamp(0, 1).toDouble());
        }
        if (total > 0 && bytes.length < total) throw const _Restart(keep: true);
        break;
      } on FreeGamesException {
        rethrow;
      } catch (e) {
        if (e is _Restart && !e.keep) bytes.clear();
        if (attempt >= 5) {
          throw FreeGamesException('Couldn\'t download ${g.title}. Check your connection and try again.');
        }
        await Future<void>.delayed(Duration(seconds: 1 << attempt.clamp(0, 4)));
      }
    }
    var data = bytes.takeBytes();
    var name = g.fileName;
    if (name.toLowerCase().endsWith('.zip') && g.console != Console.arcade) {
      final archive = ZipDecoder().decodeBytes(data);
      final rom = archive.files.where((f) => f.isFile && g.console.accepts(f.name.split('.').last.toLowerCase())).firstOrNull;
      if (rom != null) {
        name = rom.name.split('/').last;
        data = Uint8List.fromList(rom.content as List<int>);
      }
    }
    return (name, data);
  }
}

class _Restart implements Exception {
  const _Restart({this.keep = false});
  final bool keep; // keep what arrived and ask for the rest
}

/// Human name for an SPDX license id.
String licenseName(String? id) => switch (id) {
      null => 'Unknown',
      'GPL-3.0-only' => 'GPL 3.0',
      'GPL-3.0-or-later' => 'GPL 3.0 or later',
      'GPL-2.0-only' || 'GPL-2.0-or-later' => 'GPL 2.0',
      'MIT' => 'MIT',
      'Zlib' => 'zlib',
      'FSFAP' => 'FSF All Permissive',
      'CC-BY-4.0' => 'Creative Commons BY 4.0',
      'CC-BY-SA-4.0' => 'Creative Commons BY-SA 4.0',
      'CC-BY-NC-4.0' => 'Creative Commons BY-NC 4.0',
      'CC0-1.0' => 'Public domain (CC0)',
      _ => id,
    };

/// Places with many more free homebrew games that can't be downloaded
/// automatically (download them there, then use Add ROMs): itch.io tags.
const itchTags = <Console, String>{
  Console.nes: 'nes',
  Console.gb: 'gameboy',
  Console.gba: 'game-boy-advance',
  Console.snes: 'snes',
  Console.genesis: 'sega-genesis',
  Console.nds: 'nintendo-ds',
  Console.pce: 'pc-engine',
  Console.a2600: 'atari-2600',
};

Uri itchUrl(Console c) => Uri.parse('https://itch.io/games/free/tag-${itchTags[c]}');

/// One of the player's own servers.
class GameServer {
  GameServer({required this.name, required this.address, this.user = '', this.password = ''});

  factory GameServer.fromAddress(String typed) {
    final u = FreeGames.normalizeServer(typed);
    final info = Uri.decodeComponent(u.userInfo);
    final colon = info.indexOf(':');
    return GameServer(
      name: u.host,
      address: u.replace(userInfo: '').toString(),
      user: colon < 0 ? info : info.substring(0, colon),
      password: colon < 0 ? '' : info.substring(colon + 1),
    );
  }

  factory GameServer.fromJson(Map<String, dynamic> j) => GameServer(
        name: j['name'] as String? ?? '',
        address: j['address'] as String? ?? '',
        user: j['user'] as String? ?? '',
        password: j['password'] as String? ?? '',
      );

  String name;
  String address;
  String user;
  String password;

  Map<String, dynamic> toJson() => {'name': name, 'address': address, 'user': user, 'password': password};

  /// The address with the login in it, as browseServer takes it.
  String get typed {
    if (user.isEmpty) return address;
    final u = FreeGames.normalizeServer(address);
    return u.replace(userInfo: '${Uri.encodeComponent(user)}:${Uri.encodeComponent(password)}').toString();
  }
}
