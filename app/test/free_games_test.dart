import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:romrunner/models/console.dart';
import 'package:romrunner/services/free_games.dart';

void main() {
  test('the bundled catalog parses, and every game has a license and a ROM', () {
    final games = FreeGames.parseCatalog(File('assets/catalog/homebrew.json').readAsStringSync());
    expect(games.length, greaterThan(10));
    for (final g in games) {
      expect(g.license, isNotNull, reason: g.title);
      expect(g.console.accepts(g.fileName.split('.').last.toLowerCase()), isTrue, reason: g.fileName);
      expect(Uri.parse(g.url).isScheme('https'), isTrue, reason: g.url);
    }
    expect(games.map((g) => g.console).toSet(), containsAll([Console.gb, Console.gba, Console.nes]));
  });

  test('catalog games are saved under their title; server files keep their name', () {
    const cat = CatalogGame(id: 'l', title: 'Libbet: the Magic Floor', console: Console.gb, file: 'libbet.gb', url: 'https://x/libbet.gb', license: 'Zlib');
    expect(cat.libraryName('libbet.gb'), 'Libbet the Magic Floor.gb');
    const mine = CatalogGame(id: 'm', title: 'x', console: Console.gb, file: 'Mine (USA).gb', url: 'https://x/m.gb');
    expect(mine.libraryName('Mine (USA).gb'), 'Mine (USA).gb');
  });

  test('catalog systems are read by enum id, beyond the Homebrew Hub ones', () {
    expect(CatalogGame.consoleFor('pce'), Console.pce);
    expect(CatalogGame.consoleFor('a2600'), Console.a2600);
    expect(CatalogGame.consoleFor('genesis'), Console.genesis);
    expect(CatalogGame.consoleFor('gbc'), Console.gb);
    final g = CatalogGame.fromJson({'title': 'T', 'system': 'snes', 'file': 't.sfc', 'url': 'https://x/t.sfc', 'from': 'GitHub'})!;
    expect((g.console, g.from), (Console.snes, 'GitHub'));
    expect(itchTags.keys, contains(Console.genesis));
  });

  test('server addresses are normalised', () {
    expect(FreeGames.normalizeServer('192.168.1.20:8000/roms').toString(), 'http://192.168.1.20:8000/roms/');
    expect(FreeGames.normalizeServer('nas.local/games/').toString(), 'http://nas.local/games/');
    expect(FreeGames.normalizeServer('files.example.com/roms/index.json').toString(), 'https://files.example.com/roms/index.json');
  });

  test('folder listings: games and system subfolders, with basic auth', () async {
    final seen = <String, String?>{};
    final client = MockClient((req) async {
      seen[req.url.path] = req.headers['authorization'];
      return switch (req.url.path) {
        '/roms/' => http.Response('''<html><a href="../">../</a><a href="?C=N;O=D">Name</a>
          <a href="Star%20Courier.nes">Star Courier.nes</a><a href="notes.txt">notes.txt</a>
          <a href="PS1/">PS1/</a><a href="Genesis/">Genesis/</a></html>''', 200),
        '/roms/PS1/' => http.Response('<a href="Moon%20Disc.chd">Moon Disc.chd</a>', 200),
        '/roms/Genesis/' => http.Response('<a href="/roms/Genesis/Neon%20Drift.bin">x</a>', 200),
        _ => http.Response('nope', 404),
      };
    });
    final games = await FreeGames(client: client).browseServer('http://me:secret@192.168.1.20/roms/');
    expect(games.map((g) => '${g.console.name}:${g.fileName}'),
        unorderedEquals(['NES:Star Courier.nes', 'PS1:Moon Disc.chd', 'Genesis:Neon Drift.bin']));
    expect(seen['/roms/'], 'Basic ${base64Encode(utf8.encode('me:secret'))}');
    expect(seen['/roms/PS1/'], isNotNull);
    expect(games.every((g) => !g.url.contains('secret') && !g.url.endsWith('?')), isTrue);
  });

  test('a JSON index on the server works like the catalog', () async {
    final client = MockClient((req) async => http.Response(
        jsonEncode({
          'games': [
            {'title': 'Pocket Pilots', 'file': 'Pocket Pilots.nds', 'url': 'nds/Pocket%20Pilots.nds'},
          ],
        }),
        200));
    final games = await FreeGames(client: client).browseServer('https://files.example.com/roms/index.json');
    expect(games.single.console, Console.nds);
    expect(games.single.url, 'https://files.example.com/roms/nds/Pocket%20Pilots.nds');
  });

  test('a login error explains the address format', () async {
    final client = MockClient((_) async => http.Response('', 401));
    await expectLater(FreeGames(client: client).browseServer('nas.local/roms/'),
        throwsA(isA<FreeGamesException>().having((e) => e.message, 'message', contains('user:password'))));
  });

  test('downloads unpack a zip that holds a ROM', () async {
    final rom = Uint8List.fromList(List.generate(64, (i) => i));
    final zip = ZipEncoder().encode(Archive()..addFile(ArchiveFile('inner/game.gba', rom.length, rom)));
    final client = MockClient((_) async => http.Response.bytes(zip, 200));
    final g = CatalogGame(id: 'x', title: 'X', console: Console.gba, file: 'x.zip', url: 'https://e.example/x.zip');
    final progress = <double>[];
    final (name, bytes) = await FreeGames(client: client).download(g, onProgress: progress.add);
    expect(name, 'game.gba');
    expect(bytes, rom);
  });

  test('a download that drops resumes from where it stopped', () async {
    final rom = List.generate(1000, (i) => i % 251);
    final ranges = <String?>[];
    final client = MockClient.streaming((req, _) async {
      final range = req.headers['range'];
      ranges.add(range);
      if (range == null) {
        // Half the file, then the connection dies.
        final c = StreamController<List<int>>();
        c.add(rom.sublist(0, 400));
        c.addError(const SocketException('connection reset'));
        c.close();
        return http.StreamedResponse(c.stream, 200, contentLength: rom.length);
      }
      final start = int.parse(RegExp(r'bytes=(\d+)-').firstMatch(range)!.group(1)!);
      return http.StreamedResponse(Stream.value(rom.sublist(start)), 206,
          contentLength: rom.length - start, headers: {'content-range': 'bytes $start-999/1000'});
    });
    final g = CatalogGame(id: 'x', title: 'X', console: Console.gba, file: 'x.gba', url: 'https://vps.example/x.gba', size: 1000);
    final (_, bytes) = await FreeGames(client: client).download(g);
    expect(ranges, [null, 'bytes=400-']);
    expect(bytes, rom);
  });

  test('a server that ignores the range restarts the download cleanly', () async {
    final rom = List.generate(300, (i) => i % 7);
    var calls = 0;
    final client = MockClient.streaming((req, _) async {
      calls++;
      if (calls == 1) {
        final c = StreamController<List<int>>();
        c.add(rom.sublist(0, 100));
        c.addError(const SocketException('reset'));
        c.close();
        return http.StreamedResponse(c.stream, 200, contentLength: rom.length);
      }
      return http.StreamedResponse(Stream.value(rom), 200, contentLength: rom.length);
    });
    final g = CatalogGame(id: 'x', title: 'X', console: Console.gba, file: 'x.gba', url: 'https://vps.example/x.gba');
    final (_, bytes) = await FreeGames(client: client).download(g);
    expect(bytes, rom, reason: 'no duplicated first part');
  });

  group('My servers', () {
    test('an old single address becomes a server with its login split out', () {
      final s = GameServer.fromAddress('http://me:p%40ss@192.168.1.20:8000/roms');
      expect((s.name, s.address, s.user, s.password), ('192.168.1.20', 'http://192.168.1.20:8000/roms/', 'me', 'p@ss'));
      expect(Uri.parse(s.typed).userInfo, 'me:p%40ss');
      expect(GameServer.fromJson(s.toJson()).typed, s.typed);
    });

    test("a folder's index.json is used when there is one", () async {
      final paths = <String>[];
      final client = MockClient((req) async {
        paths.add(req.url.path);
        if (req.url.path == '/roms/index.json') {
          return http.Response(jsonEncode({
            'games': [
              {'title': 'Moon Disc', 'system': 'ps1', 'file': 'Moon Disc.chd', 'url': 'PS1/Moon%20Disc.chd', 'size': 1024},
              {'title': 'Big Disc', 'system': 'ps2', 'file': 'Big Disc.iso', 'url': 'PS2/Big%20Disc.iso'},
              {'title': 'Pocket Pilots', 'system': 'nds', 'file': 'Pocket Pilots.nds', 'url': 'NDS/Pocket%20Pilots.nds'},
            ],
          }), 200);
        }
        return http.Response('no listing', 404);
      });
      final games = await FreeGames(client: client)
          .browse(GameServer(name: 'VPS', address: 'https://vps.example/roms/', user: 'mig', password: 'pw'));
      expect(paths, ['/roms/index.json']);
      expect(games.map((g) => '${g.console.name}:${g.title}'), ['PS1:Moon Disc', 'DS:Pocket Pilots'],
          reason: 'only systems RomRunner plays itself');
      expect(games.first.url, 'https://vps.example/roms/PS1/Moon%20Disc.chd');
      expect(games.first.from, 'VPS');
      expect(games.first.id, startsWith('VPS|'));
      expect(games.first.auth, 'Basic ${base64Encode(utf8.encode('mig:pw'))}');
    });

    test("downloads from a server send the server's login", () async {
      String? auth;
      final client = MockClient((req) async {
        auth = req.headers['authorization'];
        return http.Response.bytes([1, 2, 3], 200);
      });
      final g = CatalogGame(id: 'x', title: 'X', console: Console.gba, file: 'x.gba', url: 'https://vps.example/x.gba')
          .withServer('VPS', 'Basic abc');
      await FreeGames(client: client).download(g);
      expect(auth, 'Basic abc');
    });
  });
}
