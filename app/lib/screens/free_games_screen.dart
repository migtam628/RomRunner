import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../models/console.dart';
import '../models/game.dart';
import '../services/free_games.dart';
import '../services/library.dart';

/// The homebrew catalog tab is switched off for now; the screen shows only
/// My servers. Set to true to bring the Homebrew tab back.
const bool kShowHomebrew = false;

/// Game downloads: games from the player's own servers and, when
/// [kShowHomebrew] is on, homebrew whose authors allow it to be shared.
/// Downloads go straight into the library. Pops with true when anything was
/// added.
class FreeGamesScreen extends StatefulWidget {
  const FreeGamesScreen({super.key, required this.owned});

  /// Library games, to mark what's already there.
  final List<Game> owned;

  @override
  State<FreeGamesScreen> createState() => _FreeGamesScreenState();
}

class _FreeGamesScreenState extends State<FreeGamesScreen> {
  final _free = FreeGames.instance;
  late final Set<String> _have = {for (final g in widget.owned) '${g.console.name}/${g.fileName}'};
  final Map<String, double> _progress = {};
  bool _added = false;

  bool _owns(CatalogGame g) =>
      _have.contains('${g.console.name}/${g.fileName}') || _have.contains('${g.console.name}/${g.libraryName(g.fileName)}');

  Future<void> _download(CatalogGame g) async {
    if (_progress.containsKey(g.id)) return;
    setState(() => _progress[g.id] = 0);
    try {
      final (name, bytes) = await _free.download(g, onProgress: (v) {
        if (mounted) setState(() => _progress[g.id] = v);
      });
      final game = await GameLibrary.instance.addDownloaded(g.libraryName(name), g.console, bytes);
      _have.add('${game.console.name}/${game.fileName}');
      _have.add('${g.console.name}/${g.fileName}');
      _have.add('${g.console.name}/${g.libraryName(g.fileName)}');
      _added = true;
      _snack('${g.title} is in your library.');
    } on FreeGamesException catch (e) {
      _snack(e.message);
    } catch (e) {
      _snack('Couldn\'t add ${g.title}: $e');
    } finally {
      if (mounted) setState(() => _progress.remove(g.id));
    }
  }

  void _snack(String m) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(m)));
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) Navigator.of(context).pop(_added);
      },
      child: kShowHomebrew
          ? DefaultTabController(
              length: 2,
              child: Scaffold(
                appBar: AppBar(
                  title: const Text('Free games'),
                  bottom: const TabBar(tabs: [Tab(text: 'Homebrew'), Tab(text: 'My servers')]),
                ),
                body: TabBarView(
                  children: [
                    _CatalogTab(
                      load: ({bool refresh = false}) => _free.catalog(refresh: refresh),
                      owns: _owns,
                      progress: _progress,
                      onDownload: _download,
                    ),
                    _ServerTab(free: _free, owns: _owns, progress: _progress, onDownload: _download),
                  ],
                ),
              ),
            )
          : Scaffold(
              appBar: AppBar(title: const Text('My servers')),
              body: _ServerTab(free: _free, owns: _owns, progress: _progress, onDownload: _download),
            ),
    );
  }
}

typedef _Loader = Future<List<CatalogGame>> Function({bool refresh});

class _CatalogTab extends StatefulWidget {
  const _CatalogTab({required this.load, required this.owns, required this.progress, required this.onDownload});
  final _Loader load;
  final bool Function(CatalogGame) owns;
  final Map<String, double> progress;
  final Future<void> Function(CatalogGame) onDownload;

  @override
  State<_CatalogTab> createState() => _CatalogTabState();
}

class _CatalogTabState extends State<_CatalogTab> with AutomaticKeepAliveClientMixin {
  List<CatalogGame>? _games;
  Console? _filter;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _reload();
  }

  Future<void> _reload({bool refresh = false}) async {
    final g = await widget.load(refresh: refresh);
    if (mounted) setState(() => _games = g);
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final theme = Theme.of(context);
    final games = _games;
    if (games == null) return const Center(child: CircularProgressIndicator());
    final systems = [for (final c in Console.values) if (games.any((g) => g.console == c)) c];
    final shown = _filter == null ? games : games.where((g) => g.console == _filter).toList();
    return RefreshIndicator(
      onRefresh: () => _reload(refresh: true),
      child: CustomScrollView(
        slivers: [
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
              child: Text(
                'New games made by the homebrew community for classic systems. Each one is free, and its '
                'authors allow it to be shared under the license shown. From Homebrew Hub and open-source '
                'projects on GitHub.',
                style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant),
              ),
            ),
          ),
          SliverToBoxAdapter(
            child: SizedBox(
              height: 52,
              child: ListView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                children: [
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    child: ChoiceChip(
                        label: Text('All (${games.length})'),
                        selected: _filter == null,
                        onSelected: (_) => setState(() => _filter = null)),
                  ),
                  for (final c in systems)
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      child: ChoiceChip(
                        label: Text('${c.name} (${games.where((g) => g.console == c).length})'),
                        selected: _filter == c,
                        onSelected: (_) => setState(() => _filter = c),
                      ),
                    ),
                ],
              ),
            ),
          ),
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 24),
            sliver: SliverGrid(
              gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                maxCrossAxisExtent: 260,
                mainAxisExtent: 268,
                crossAxisSpacing: 12,
                mainAxisSpacing: 12,
              ),
              delegate: SliverChildBuilderDelegate(
                (context, i) {
                  final g = shown[i];
                  return _GameCard(
                    game: g,
                    owned: widget.owns(g),
                    progress: widget.progress[g.id],
                    onTap: () => _details(g),
                    onDownload: () => widget.onDownload(g),
                  );
                },
                childCount: shown.length,
              ),
            ),
          ),
          SliverToBoxAdapter(child: _ItchCard(console: _filter)),
        ],
      ),
    );
  }

  void _details(CatalogGame g) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      useSafeArea: true,
      constraints: const BoxConstraints(maxWidth: 640),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheet) => _Details(
          game: g,
          owned: widget.owns(g),
          progress: widget.progress[g.id],
          onDownload: () async {
            final f = widget.onDownload(g);
            setSheet(() {});
            await f;
            if (ctx.mounted) setSheet(() {});
            if (mounted) setState(() {});
          },
        ),
      ),
    );
  }
}

class _GameCard extends StatelessWidget {
  const _GameCard({required this.game, required this.owned, required this.progress, required this.onTap, required this.onDownload});
  final CatalogGame game;
  final bool owned;
  final double? progress;
  final VoidCallback onTap;
  final VoidCallback onDownload;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final c = game.console;
    return Card(
      clipBehavior: Clip.antiAlias,
      margin: EdgeInsets.zero,
      child: InkWell(
        onTap: onTap,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(child: _Shot(game: game)),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(game.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: theme.textTheme.titleSmall),
                        const SizedBox(height: 2),
                        Row(children: [
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                            decoration: BoxDecoration(color: c.color.withValues(alpha: 0.2), borderRadius: BorderRadius.circular(6)),
                            child: Text(c.name, style: theme.textTheme.labelSmall?.copyWith(color: Color.lerp(c.color, Colors.white, 0.4))),
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(game.developer, maxLines: 1, overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
                          ),
                        ]),
                      ],
                    ),
                  ),
                  _DownloadButton(owned: owned, progress: progress, onPressed: onDownload),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Shot extends StatelessWidget {
  const _Shot({required this.game});
  final CatalogGame game;

  @override
  Widget build(BuildContext context) {
    final c = game.console;
    final fallback = DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(colors: [c.color, Color.lerp(c.color, Colors.black, 0.45)!], begin: Alignment.topLeft, end: Alignment.bottomRight),
      ),
      child: Center(child: Text(c.name.toUpperCase(), style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 20, color: Colors.white))),
    );
    if (game.screenshot == null) return fallback;
    return ColoredBox(
      color: Colors.black,
      child: Image.network(
        game.screenshot!,
        fit: BoxFit.contain,
        filterQuality: FilterQuality.none,
        errorBuilder: (_, _, _) => fallback,
      ),
    );
  }
}

class _DownloadButton extends StatelessWidget {
  const _DownloadButton({required this.owned, required this.progress, required this.onPressed});
  final bool owned;
  final double? progress;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    if (progress != null) {
      return SizedBox.square(
        dimension: 40,
        child: Padding(
          padding: const EdgeInsets.all(10),
          child: CircularProgressIndicator(strokeWidth: 2.5, value: progress! > 0 ? progress : null),
        ),
      );
    }
    if (owned) {
      return const Tooltip(
        message: 'In your library',
        child: SizedBox.square(dimension: 40, child: Icon(Icons.check_circle_rounded, color: Colors.greenAccent)),
      );
    }
    return IconButton.filledTonal(tooltip: 'Download', onPressed: onPressed, icon: const Icon(Icons.download_rounded));
  }
}

class _Details extends StatelessWidget {
  const _Details({required this.game, required this.owned, required this.progress, required this.onDownload});
  final CatalogGame game;
  final bool owned;
  final double? progress;
  final VoidCallback onDownload;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant);
    return ListView(
      shrinkWrap: true,
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
      children: [
        ClipRRect(borderRadius: BorderRadius.circular(12), child: AspectRatio(aspectRatio: 10 / 9, child: _Shot(game: game))),
        const SizedBox(height: 16),
        Text(game.title, style: theme.textTheme.headlineSmall),
        const SizedBox(height: 4),
        Text([game.console.fullName, if (game.developer.isNotEmpty) game.developer, if (game.year.isNotEmpty) game.year].join(' · '),
            style: muted),
        if (game.description.isNotEmpty) ...[const SizedBox(height: 12), Text(game.description)],
        const SizedBox(height: 16),
        if (game.license != null)
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.verified_outlined),
            title: Text('License: ${licenseName(game.license)}'),
            subtitle: Text([
              game.assetLicense != null
                  ? 'Art and music: ${licenseName(game.assetLicense)}'
                  : 'Free to download, play and share under this license',
              if (game.from != null) 'From ${game.from}',
            ].join(' · ')),
          ),
        Wrap(spacing: 8, children: [
          if (game.page != null)
            TextButton.icon(
              onPressed: () => launchUrl(Uri.parse(game.page!), mode: LaunchMode.externalApplication),
              icon: const Icon(Icons.open_in_new_rounded, size: 18),
              label: const Text('Game page'),
            ),
          if (game.source != null)
            TextButton.icon(
              onPressed: () => launchUrl(Uri.parse(game.source!), mode: LaunchMode.externalApplication),
              icon: const Icon(Icons.code_rounded, size: 18),
              label: const Text('Source code'),
            ),
        ]),
        const SizedBox(height: 12),
        FilledButton.icon(
          onPressed: owned || progress != null ? null : onDownload,
          icon: progress != null
              ? const SizedBox.square(dimension: 18, child: CircularProgressIndicator(strokeWidth: 2))
              : Icon(owned ? Icons.check_rounded : Icons.download_rounded),
          label: Text(owned ? 'In your library' : progress != null ? 'Downloading…' : 'Download to library'),
        ),
      ],
    );
  }
}

/// Links to itch.io, where many more free homebrew games live; those are
/// downloaded in the browser and added with Add ROMs.
class _ItchCard extends StatelessWidget {
  const _ItchCard({this.console});
  final Console? console;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final systems = console == null ? itchTags.keys.toList() : [if (itchTags.containsKey(console)) console!];
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 28),
      child: Card(
        margin: EdgeInsets.zero,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('More free homebrew on itch.io', style: theme.textTheme.titleSmall),
              const SizedBox(height: 4),
              Text(
                'Hundreds more free games, shared by their makers. Download one in your browser, then add it '
                'with Add ROMs.',
                style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final c in systems)
                    ActionChip(
                      avatar: const Icon(Icons.open_in_new_rounded, size: 16),
                      label: Text(c.name),
                      onPressed: () => launchUrl(itchUrl(c), mode: LaunchMode.externalApplication),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ServerTab extends StatefulWidget {
  const _ServerTab({required this.free, required this.owns, required this.progress, required this.onDownload});
  final FreeGames free;
  final bool Function(CatalogGame) owns;
  final Map<String, double> progress;
  final Future<void> Function(CatalogGame) onDownload;

  @override
  State<_ServerTab> createState() => _ServerTabState();
}

class _ServerTabState extends State<_ServerTab> with AutomaticKeepAliveClientMixin {
  List<GameServer> _servers = [];
  final Map<String, List<CatalogGame>> _games = {}; // by server name
  final Map<String, String> _errors = {};
  final Set<String> _loading = {};
  String? _selected; // null: all servers
  String _query = '';
  bool _ready = false;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    widget.free.servers().then((list) {
      if (!mounted) return;
      setState(() {
        _servers = list;
        _ready = true;
      });
      for (final s in list) {
        _browse(s);
      }
    });
  }

  Future<void> _browse(GameServer s) async {
    setState(() {
      _loading.add(s.name);
      _errors.remove(s.name);
    });
    try {
      final games = await widget.free.browse(s);
      if (mounted) setState(() => _games[s.name] = games);
    } on FreeGamesException catch (e) {
      if (mounted) setState(() => _errors[s.name] = e.message);
    } catch (e) {
      if (mounted) setState(() => _errors[s.name] = 'Couldn\'t read ${s.address}: $e');
    } finally {
      if (mounted) setState(() => _loading.remove(s.name));
    }
  }

  Future<void> _edit([GameServer? existing]) async {
    final result = await showDialog<_ServerEdit>(
      context: context,
      builder: (_) => _ServerDialog(server: existing, taken: {for (final s in _servers) if (s != existing) s.name}),
    );
    if (result == null || !mounted) return;
    setState(() {
      if (existing != null) {
        _games.remove(existing.name);
        _errors.remove(existing.name);
        if (_selected == existing.name) _selected = result.server?.name;
      }
      if (result.server == null) {
        _servers.remove(existing);
      } else if (existing != null) {
        _servers[_servers.indexOf(existing)] = result.server!;
      } else {
        _servers.add(result.server!);
      }
    });
    await widget.free.saveServers(_servers);
    if (result.server != null) await _browse(result.server!);
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final theme = Theme.of(context);
    final muted = theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant);
    if (!_ready) return const Center(child: CircularProgressIndicator());
    if (_servers.isEmpty) {
      return ListView(
        padding: const EdgeInsets.all(24),
        children: [
          Icon(Icons.dns_outlined, size: 44, color: theme.colorScheme.primary),
          const SizedBox(height: 12),
          Text('Your own game servers', style: theme.textTheme.titleLarge, textAlign: TextAlign.center),
          const SizedBox(height: 8),
          Text(
            'Download the games you dumped yourself from your computer, NAS or VPS to this device. The easiest '
            'is RomRunner Server: one small program with a web page to upload and sort your games. Any web '
            'folder listing works too (nginx, Caddy, a NAS share, "python3 -m http.server"). Add as many '
            'servers as you like.',
            style: muted,
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 20),
          Center(child: FilledButton.icon(onPressed: _edit, icon: const Icon(Icons.add), label: const Text('Add a server'))),
        ],
      );
    }
    final shown = <CatalogGame>[
      for (final s in _servers)
        if (_selected == null || _selected == s.name) ...?_games[s.name],
    ].where((g) => _query.isEmpty || g.title.toLowerCase().contains(_query.toLowerCase())).toList()
      ..sort((a, b) => a.title.toLowerCase().compareTo(b.title.toLowerCase()));
    final total = _servers.fold<int>(0, (n, s) => n + (_games[s.name]?.length ?? 0));
    return RefreshIndicator(
      onRefresh: () => Future.wait([for (final s in _servers) _browse(s)]),
      child: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
        children: [
          SizedBox(
            height: 44,
            child: ListView(
              scrollDirection: Axis.horizontal,
              children: [
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: ChoiceChip(
                    label: Text('All ($total)'),
                    selected: _selected == null,
                    onSelected: (_) => setState(() => _selected = null),
                  ),
                ),
                for (final s in _servers)
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: GestureDetector(
                      onLongPress: () => _edit(s),
                      child: ChoiceChip(
                        avatar: _loading.contains(s.name)
                            ? const SizedBox.square(dimension: 14, child: CircularProgressIndicator(strokeWidth: 2))
                            : _errors.containsKey(s.name)
                                ? Icon(Icons.error_outline, size: 16, color: theme.colorScheme.error)
                                : null,
                        label: Text('${s.name} (${_games[s.name]?.length ?? 0})'),
                        selected: _selected == s.name,
                        onSelected: (_) => setState(() => _selected = s.name),
                      ),
                    ),
                  ),
                ActionChip(avatar: const Icon(Icons.add, size: 16), label: const Text('Add'), onPressed: _edit),
              ],
            ),
          ),
          if (_selected != null)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: () => _edit(_servers.firstWhere((s) => s.name == _selected)),
                icon: const Icon(Icons.edit_outlined, size: 18),
                label: Text('Edit $_selected'),
              ),
            ),
          for (final e in _errors.entries)
            if (_selected == null || _selected == e.key)
              Card(
                color: theme.colorScheme.errorContainer,
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Text('${e.key}: ${e.value}', style: TextStyle(color: theme.colorScheme.onErrorContainer)),
                ),
              ),
          if (total > 8)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: TextField(
                decoration: const InputDecoration(prefixIcon: Icon(Icons.search_rounded), hintText: 'Search', isDense: true),
                onChanged: (v) => setState(() => _query = v),
              ),
            ),
          const SizedBox(height: 8),
          for (final g in shown)
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: CircleAvatar(
                backgroundColor: g.console.color.withValues(alpha: 0.2),
                child: Text(g.console.name.length > 3 ? g.console.name.substring(0, 3) : g.console.name,
                    style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: Color.lerp(g.console.color, Colors.white, 0.4))),
              ),
              title: Text(g.title),
              subtitle: Text(
                [if (_selected == null && _servers.length > 1) g.from ?? '', g.console.name, if (g.size != null && g.size! > 0) _size(g.size!)]
                    .where((x) => x.isNotEmpty)
                    .join(' · '),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              trailing: _DownloadButton(
                owned: widget.owns(g),
                progress: widget.progress[g.id],
                onPressed: () async {
                  final f = widget.onDownload(g);
                  setState(() {});
                  await f;
                  if (mounted) setState(() {});
                },
              ),
            ),
          if (shown.isEmpty && _loading.isEmpty && _errors.isEmpty)
            Padding(padding: const EdgeInsets.all(24), child: Text('No games found.', style: muted, textAlign: TextAlign.center)),
          const SizedBox(height: 12),
          Text('Long-press a server to edit or remove it. Pull down to refresh.', style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
        ],
      ),
    );
  }

  static String _size(int b) => b >= 1 << 30
      ? '${(b / (1 << 30)).toStringAsFixed(1)} GB'
      : b >= 1 << 20
          ? '${(b / (1 << 20)).toStringAsFixed(0)} MB'
          : '${(b / 1024).ceil()} KB';
}

class _ServerEdit {
  const _ServerEdit(this.server);

  /// null: remove.
  final GameServer? server;
}

class _ServerDialog extends StatefulWidget {
  const _ServerDialog({this.server, required this.taken});
  final GameServer? server;
  final Set<String> taken;

  @override
  State<_ServerDialog> createState() => _ServerDialogState();
}

class _ServerDialogState extends State<_ServerDialog> {
  late final _name = TextEditingController(text: widget.server?.name ?? '');
  late final _address = TextEditingController(text: widget.server?.address ?? '');
  late final _user = TextEditingController(text: widget.server?.user ?? '');
  late final _password = TextEditingController(text: widget.server?.password ?? '');
  String? _error;

  @override
  void dispose() {
    for (final c in [_name, _address, _user, _password]) {
      c.dispose();
    }
    super.dispose();
  }

  void _save() {
    final address = _address.text.trim();
    if (address.isEmpty) return setState(() => _error = 'Enter the server\'s address.');
    final Uri uri;
    try {
      uri = FreeGames.normalizeServer(address);
    } catch (_) {
      return setState(() => _error = 'That doesn\'t look like an address.');
    }
    var name = _name.text.trim();
    if (name.isEmpty) name = uri.host;
    if (widget.taken.contains(name)) return setState(() => _error = 'You already have a server called $name.');
    Navigator.of(context).pop(_ServerEdit(GameServer(
      name: name,
      address: uri.replace(userInfo: '').toString(),
      user: _user.text.trim(),
      password: _password.text,
    )));
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.server == null ? 'Add a server' : 'Edit server'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: _name,
              autofocus: true,
              textInputAction: TextInputAction.next,
              decoration: const InputDecoration(labelText: 'Name', hintText: 'Mac mini, NAS, VPS…'),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _address,
              autocorrect: false,
              keyboardType: TextInputType.url,
              textInputAction: TextInputAction.next,
              decoration: const InputDecoration(labelText: 'Address', hintText: 'http://192.168.1.20:8686/'),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _user,
              autocorrect: false,
              textInputAction: TextInputAction.next,
              decoration: const InputDecoration(labelText: 'Username (optional)'),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _password,
              obscureText: true,
              autocorrect: false,
              decoration: const InputDecoration(labelText: 'Password (optional)'),
              onSubmitted: (_) => _save(),
            ),
            if (_error != null) ...[
              const SizedBox(height: 12),
              Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
            ],
          ],
        ),
      ),
      actions: [
        if (widget.server != null)
          TextButton(
            onPressed: () => Navigator.of(context).pop(const _ServerEdit(null)),
            child: Text('Remove', style: TextStyle(color: Theme.of(context).colorScheme.error)),
          ),
        TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Cancel')),
        FilledButton(onPressed: _save, child: const Text('Save')),
      ],
    );
  }
}
