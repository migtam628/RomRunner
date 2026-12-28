// Screenshot scenes for the README and the website.
//
// Puts RomRunner's real in-game widgets (touch controller, pause menu,
// layout editor, AI help sheet) over an original stand-in game picture, so
// the pictures show the app without any commercial game in them.
//
//   python3 tool/screenshots/make_frames.py build/web/frames
//   flutter build web -t tool/screenshots/shots.dart
//   then capture every scene with tool/screenshots/capture.py
import 'package:flutter/material.dart';
import 'package:romrunner/main.dart' show RomRunnerApp;
import 'package:romrunner/models/console.dart';
import 'package:romrunner/models/control_layout.dart';
import 'package:romrunner/services/ai_help.dart';
import 'package:romrunner/widgets/ai_settings_card.dart';
import 'package:romrunner/widgets/help_sheet.dart';
import 'package:romrunner/widgets/layout_editor.dart';
import 'package:romrunner/widgets/pause_menu.dart';
import 'package:romrunner/widgets/touch_controller.dart';

void main() {
  final q = Uri.base.queryParameters;
  final scene = q['scene'] ?? 'play';
  if (scene == 'library') return runApp(const RomRunnerApp());
  if (scene == 'ai') {
    AiSettings.useForTesting(AiSettings(provider: AiProvider.xai, apiKey: 'xai-demo-key-0000000000000000')
      ..keys['anthropic'] = 'sk-ant-demo'
      ..keys['openai'] = 'sk-demo');
  }
  runApp(_ShotApp(scene: scene));
}

class _Frame {
  const _Frame(this.file, this.aspect, this.height, this.console, this.title);
  final String file;
  final double aspect;
  final int height;
  final Console console;
  final String title;
}

const _frames = {
  'platformer': _Frame('platformer', 3 / 2, 160, Console.gba, 'Crystal Trail'),
  'rpg': _Frame('rpg', 4 / 3, 224, Console.snes, 'Riverlight Saga'),
  'puzzle': _Frame('puzzle', 10 / 9, 144, Console.gb, 'Gem Drop'),
  'racer': _Frame('racer', 4 / 3, 240, Console.n64, 'Turbo Valley'),
};

class _ShotApp extends StatelessWidget {
  const _ShotApp({required this.scene});
  final String scene;

  @override
  Widget build(BuildContext context) {
    final scheme = ColorScheme.fromSeed(
      seedColor: const Color(0xFF7C5CFF),
      brightness: Brightness.dark,
      surface: const Color(0xFF0F1015),
    );
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: ThemeData(colorScheme: scheme, scaffoldBackgroundColor: Colors.black),
      home: _Scene(scene: scene),
    );
  }
}

class _Scene extends StatefulWidget {
  const _Scene({required this.scene});
  final String scene;

  @override
  State<_Scene> createState() => _SceneState();
}

class _SceneState extends State<_Scene> {
  final _portrait = ControlLayout();
  final _landscape = ControlLayout();
  String? _selected;

  String get scene => widget.scene;
  bool get editing => scene == 'editor';

  @override
  Widget build(BuildContext context) => scene == 'ai' ? _aiSettings(context) : _game(context);

  Widget _aiSettings(BuildContext context) => Scaffold(
        backgroundColor: Theme.of(context).colorScheme.surface,
        appBar: AppBar(title: const Text('Settings'), backgroundColor: Theme.of(context).colorScheme.surface),
        body: ListView(padding: const EdgeInsets.all(16), children: const [AiSettingsSection()]),
      );

  _Frame get frame => _frames[Uri.base.queryParameters['frame'] ??
      switch (scene) {
        'help' || 'land' || 'aisetup' => 'rpg',
        'editor' => 'puzzle',
        'n64' => 'racer',
        _ => 'platformer',
      }]!;

  @override
  void initState() {
    super.initState();
    if (editing) _selected = 'face_a';
    WidgetsBinding.instance.addPostFrameCallback((_) => _open());
  }

  Future<void> _open() async {
    await Future<void>.delayed(const Duration(milliseconds: 300));
    if (!mounted || scene == 'ai') return;
    if (scene == 'pause') {
      final now = DateTime.now();
      showDialog<void>(
        context: context,
        barrierColor: Colors.black.withValues(alpha: 0.6),
        builder: (_) => PauseMenu(
          title: frame.title,
          console: frame.console,
          slot: 1,
          saved: {
            1: now.subtract(const Duration(minutes: 4)),
            2: now.subtract(const Duration(hours: 3)),
          },
          fastForward: false,
          touchVisible: true,
          showTouchToggle: true,
        ),
      );
    } else if (scene == 'aisetup') {
      AiSettings.useForTesting(AiSettings());
      HelpSheet.show(context, session: AiHelpSession(title: frame.title, console: frame.console));
    } else if (scene == 'help') {
      AiSettings.useForTesting(AiSettings(apiKey: 'sk-demo'));
      final session = AiHelpSession(title: frame.title, console: frame.console)
        ..turns.add(AiTurn.user('Where do I go next?'))
        ..turns.add(AiTurn.assistant(
          'You\'re in **Willow Village**, talking to the **Elder**. The bridge east is broken, so the way forward '
          'is the cave he mentions.\n\n'
          '1. Walk **down and left** along the sand path to the river bank.\n'
          '2. Follow the bank **right** past the broken bridge until you reach the cliff.\n'
          '3. The **East Cave** entrance is behind the two trees; press **A** at the dark gap.\n'
          '4. Bring the **Lantern** from the Elder\'s hut first, or the cave stays pitch black.',
          const [],
        ));
      HelpSheet.show(context, session: session);
    }
  }

  Widget _game(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: LayoutBuilder(builder: (context, c) {
        final area = c.biggest;
        final portrait = area.height > area.width;
        final layout = portrait ? _portrait : _landscape;
        final rect = layout.screenRect(area, frame.aspect, frame.height);
        final color = frame.console.color;
        return Stack(children: [
          Positioned.fill(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: portrait
                    ? LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [Colors.black, Color.lerp(const Color(0xFF14161C), color, 0.06)!],
                      )
                    : RadialGradient(
                        radius: 1.2,
                        colors: [Colors.black, Color.lerp(const Color(0xFF14161C), color, 0.06)!],
                      ),
              ),
            ),
          ),
          Positioned.fromRect(
            rect: rect,
            child: DecoratedBox(
              decoration: BoxDecoration(
                boxShadow: [BoxShadow(color: color.withValues(alpha: 0.18), blurRadius: 24, spreadRadius: 1)],
              ),
              child: Image.network('frames/${frame.file}.png', fit: BoxFit.fill, filterQuality: FilterQuality.none),
            ),
          ),
          Positioned.fill(
            child: TouchController(
              console: frame.console,
              layout: layout,
              screenRect: rect,
              onChanged: (_) {},
              editing: editing,
              selected: _selected,
              onSelect: (id) => setState(() => _selected = id),
              onEdited: () => setState(() {}),
            ),
          ),
          if (editing)
            LayoutEditorBar(
              console: frame.console,
              layout: layout,
              selected: _selected,
              onChanged: () => setState(() {}),
              onResetAll: () {},
              onDone: () {},
            ),
        ]);
      }),
    );
  }
}
