import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../models/console.dart';
import '../models/game.dart';
import '../services/free_games.dart';
import '../services/library.dart';

/// Free Games: homebrew whose authors allow it to be shared, and games from
/// the player's own server. Downloads go straight into the library.
/// Pops with true when anything was added.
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
      child: DefaultTabController(
        length: 2,
        child: Scaffold(
          appBar: AppBar(
            title: const Text('Free games'),
            bottom: const TabBar(tabs: [Tab(text: 'Homebrew'), Tab(text: 'My server')]),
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
  final _url = TextEditingController();
  List<CatalogGame>? _games;
  String? _error;
  bool _loading = false;
  String _query = '';

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    widget.free.serverUrl().then((u) {
      if (u != null && u.isNotEmpty && mounted) {
        _url.text = u;
        _browse();
      }
    });
  }

  @override
  void dispose() {
    _url.dispose();
    super.dispose();
  }

  Future<void> _browse() async {
    final u = _url.text.trim();
    if (u.isEmpty) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final games = await widget.free.browseServer(u);
      await widget.free.setServerUrl(u);
      if (mounted) setState(() => _games = games);
    } on FreeGamesException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (e) {
      if (mounted) setState(() => _error = 'Couldn\'t read that address: $e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final theme = Theme.of(context);
    final muted = theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant);
    final games = _games
        ?.where((g) => _query.isEmpty || g.title.toLowerCase().contains(_query.toLowerCase()))
        .toList();
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Text(
          'Download your own game dumps from your NAS, computer or server to this device. Point RomRunner at '
          'a web folder listing (nginx, Apache, Caddy, a NAS web share, or "python3 -m http.server" in your '
          'ROMs folder) or at a JSON index.',
          style: muted,
        ),
        const SizedBox(height: 12),
        Row(children: [
          Expanded(
            child: TextField(
              controller: _url,
              autocorrect: false,
              keyboardType: TextInputType.url,
              decoration: const InputDecoration(
                labelText: 'Server address',
                hintText: 'http://192.168.1.20:8000/roms/',
                border: OutlineInputBorder(),
              ),
              onSubmitted: (_) => _browse(),
            ),
          ),
          const SizedBox(width: 8),
          FilledButton(onPressed: _loading ? null : _browse, child: Text(_loading ? 'Loading…' : 'Browse')),
        ]),
        const SizedBox(height: 6),
        Text('Subfolders named after a system (GBA/, PS1/, Genesis/…) are read too. For a login, use '
            'http://user:password@host/roms/.',
            style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
        if (_error != null) ...[
          const SizedBox(height: 12),
          Card(
            color: theme.colorScheme.errorContainer,
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Text(_error!, style: TextStyle(color: theme.colorScheme.onErrorContainer)),
            ),
          ),
        ],
        if (games != null) ...[
          const SizedBox(height: 16),
          if (_games!.length > 8)
            TextField(
              decoration: const InputDecoration(prefixIcon: Icon(Icons.search_rounded), hintText: 'Search', isDense: true),
              onChanged: (v) => setState(() => _query = v),
            ),
          const SizedBox(height: 8),
          Text('${_games!.length} games found', style: muted),
          for (final g in games)
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: CircleAvatar(
                backgroundColor: g.console.color.withValues(alpha: 0.2),
                child: Text(g.console.name.length > 3 ? g.console.name.substring(0, 3) : g.console.name,
                    style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: Color.lerp(g.console.color, Colors.white, 0.4))),
              ),
              title: Text(g.title),
              subtitle: Text(g.fileName, maxLines: 1, overflow: TextOverflow.ellipsis),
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
        ],
      ],
    );
  }
}
