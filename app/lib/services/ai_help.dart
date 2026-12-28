import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import '../models/console.dart';
import 'ai_settings_native.dart' if (dart.library.js_interop) 'ai_settings_web.dart' as impl;

/// Where AI help sends its questions. Anthropic uses its Messages API (with
/// web search); every other provider speaks the OpenAI Chat Completions
/// format, so one code path covers OpenAI, Gemini, Grok, Kimi, DeepSeek,
/// OpenRouter, a local Ollama server or any compatible proxy.
enum AiProvider {
  anthropic(
    label: 'Claude',
    company: 'Anthropic',
    baseUrl: AiSettings.anthropicUrl,
    keyUrl: 'https://console.anthropic.com/settings/keys',
    keyHint: 'sk-ant-…',
    webSearch: true,
    models: [
      ('claude-sonnet-5-5', 'Claude Sonnet 5.5', 'Balanced (recommended)'),
      ('claude-haiku-5-5', 'Claude Haiku 5.5', 'Fastest, cheapest'),
      ('claude-opus-5-5', 'Claude Opus 5.5', 'Most capable'),
    ],
  ),
  openai(
    label: 'ChatGPT',
    company: 'OpenAI',
    baseUrl: 'https://api.openai.com/v1',
    keyUrl: 'https://platform.openai.com/api-keys',
    keyHint: 'sk-…',
    models: [
      ('gpt-6.2-sol', 'GPT-6.2 Sol', 'Balanced'),
      ('gpt-6.2-astra', 'GPT-6.2 Astra', 'Most capable'),
      ('gpt-5.6-luna', 'GPT-5.6 Luna', 'Fast, cheap'),
    ],
  ),
  gemini(
    label: 'Gemini',
    company: 'Google',
    baseUrl: 'https://generativelanguage.googleapis.com/v1beta/openai',
    keyUrl: 'https://aistudio.google.com/apikey',
    keyHint: 'AIza…',
    models: [
      ('gemini-3.8-flash', 'Gemini 3.8 Flash', 'Fast, cheap'),
    ],
  ),
  xai(
    label: 'Grok',
    company: 'xAI',
    baseUrl: 'https://api.x.ai/v1',
    keyUrl: 'https://console.x.ai',
    keyHint: 'xai-…',
    models: [
      ('grok-4.7', 'Grok 4.7', 'Latest'),
      ('grok-4.6', 'Grok 4.6', 'Previous'),
    ],
  ),
  moonshot(
    label: 'Kimi',
    company: 'Moonshot AI',
    baseUrl: 'https://api.moonshot.ai/v1',
    keyUrl: 'https://platform.moonshot.ai/console/api-keys',
    keyHint: 'sk-…',
    models: [
      ('kimi-k3', 'Kimi K3', 'Most capable'),
      ('kimi-k2.6', 'Kimi K2.6', 'Cheaper'),
    ],
  ),
  deepseek(
    label: 'DeepSeek',
    company: 'DeepSeek',
    baseUrl: 'https://api.deepseek.com/v1',
    keyUrl: 'https://platform.deepseek.com/api_keys',
    keyHint: 'sk-…',
    vision: false,
    models: [
      ('deepseek-chat', 'DeepSeek Chat', 'Text only: can\'t see the screen'),
    ],
  ),
  openrouter(
    label: 'OpenRouter',
    company: 'OpenRouter (hundreds of models, one key)',
    baseUrl: 'https://openrouter.ai/api/v1',
    keyUrl: 'https://openrouter.ai/keys',
    keyHint: 'sk-or-…',
    webSearch: true,
    models: [
      ('openrouter/auto', 'Auto', 'OpenRouter picks a model'),
      ('moonshotai/kimi-k2.5', 'Kimi K2.5', 'Moonshot AI'),
      ('x-ai/grok-4', 'Grok 4', 'xAI'),
    ],
  ),
  ollama(
    label: 'Ollama',
    company: 'Local models on your own computer',
    baseUrl: 'http://localhost:11434/v1',
    keyUrl: 'https://ollama.com/search?c=vision',
    keyHint: '',
    needsKey: false,
    models: [
      ('qwen3-vl', 'Qwen3-VL', 'Vision model; run `ollama pull qwen3-vl`'),
      ('llava', 'LLaVA', 'Smaller vision model'),
    ],
  ),
  custom(
    label: 'Other',
    company: 'Any OpenAI-compatible server',
    baseUrl: '',
    keyUrl: '',
    keyHint: 'optional',
    needsKey: false,
    models: [],
  );

  const AiProvider({
    required this.label,
    required this.company,
    required this.baseUrl,
    required this.keyUrl,
    required this.keyHint,
    required this.models,
    this.webSearch = false,
    this.vision = true,
    this.needsKey = true,
  });

  /// Short name shown in the app ("Claude", "Grok", "Kimi"…).
  final String label;
  final String company;

  /// Default API address: the Messages URL for Anthropic, otherwise the
  /// OpenAI-style base that `/chat/completions` and `/models` hang off.
  final String baseUrl;
  final String keyUrl;
  final String keyHint;

  /// Suggested models: (id, name, note). Any other id can be typed in.
  final List<(String, String, String)> models;

  /// Can look things up on the web for this request format.
  final bool webSearch;

  /// Accepts the screenshot.
  final bool vision;
  final bool needsKey;

  bool get openAiCompatible => this != anthropic;
  String get defaultModel => models.isEmpty ? '' : models.first.$1;

  /// Stable id used in the settings file.
  String get key => name;

  static AiProvider byKey(String? k) => values.firstWhere((p) => p.name == k, orElse: () => anthropic);
}

/// "Ask for help" while playing: the paused game's picture, its title and
/// system and the player's question go to the chosen AI, which (for Claude
/// and OpenRouter) can also search the web for guides and cite its sources.
///
/// The player brings their own API key (Settings → AI help); it stays on the
/// device. Keys, models and endpoints are kept per provider, so switching
/// back and forth doesn't lose them. [endpoint] can point at a proxy that
/// adds the key server-side instead, so no key has to be on the device.
class AiSettings {
  AiSettings({
    this.provider = AiProvider.anthropic,
    String apiKey = '',
    String? model,
    String endpoint = '',
    this.webSearch = true,
    this.showButton = true,
  }) {
    if (apiKey.isNotEmpty) keys[provider.key] = apiKey;
    if (model != null) models[provider.key] = model;
    if (endpoint.isNotEmpty) endpoints[provider.key] = endpoint;
  }

  AiProvider provider;
  final Map<String, String> keys = {};
  final Map<String, String> models = {};
  final Map<String, String> endpoints = {};
  bool webSearch;
  bool showButton;

  /// The current provider's key, model and custom endpoint.
  String get apiKey => keys[provider.key] ?? '';
  set apiKey(String v) => v.isEmpty ? keys.remove(provider.key) : keys[provider.key] = v;
  String get model => models[provider.key] ?? provider.defaultModel;
  set model(String v) => models[provider.key] = v;

  /// Empty: the provider's own API. Otherwise a compatible URL.
  String get endpoint => endpoints[provider.key] ?? '';
  set endpoint(String v) => v.isEmpty ? endpoints.remove(provider.key) : endpoints[provider.key] = v;

  static const defaultModel = 'claude-sonnet-5-5';
  static const anthropicUrl = 'https://api.anthropic.com/v1/messages';

  /// Claude's models, kept for older callers.
  static List<(String, String, String)> get modelsList => AiProvider.anthropic.models;

  static String modelName(String id, [AiProvider? p]) {
    for (final prov in p == null ? AiProvider.values : [p]) {
      for (final m in prov.models) {
        if (m.$1 == id) return m.$2;
      }
    }
    return id;
  }

  /// Ready to ask: a key, a custom endpoint that supplies one, or a
  /// provider that needs none (a local Ollama server). "Other" needs an
  /// address.
  bool get configured {
    if (provider == AiProvider.custom) return endpoint.trim().isNotEmpty && model.trim().isNotEmpty;
    return apiKey.trim().isNotEmpty || endpoint.trim().isNotEmpty || !provider.needsKey;
  }

  /// Whether this request can search the web.
  bool get searches => webSearch && provider.webSearch;

  /// Where requests go.
  String get url => provider == AiProvider.anthropic
      ? normalizeEndpoint(endpoint)
      : chatCompletionsUrl(endpoint.trim().isEmpty ? provider.baseUrl : endpoint);

  /// The OpenAI-style base (for listing models).
  String get openAiBase {
    final u = url;
    return u.endsWith('/chat/completions') ? u.substring(0, u.length - '/chat/completions'.length) : u;
  }

  /// The Messages API address for what was typed in Custom endpoint:
  /// empty means Anthropic; a bare host ("https://api.anthropic.com") or a
  /// path ending in /v1 gets /v1/messages added, since the bare host answers
  /// 404 with an empty body.
  static String normalizeEndpoint(String typed) {
    var e = typed.trim();
    if (e.isEmpty) return anthropicUrl;
    if (!e.contains('://')) e = 'https://$e';
    final u = Uri.tryParse(e);
    if (u == null || u.host.isEmpty) return e;
    var path = u.path.replaceAll(RegExp(r'/+$'), '');
    if (path.isEmpty) {
      path = '/v1/messages';
    } else if (path.endsWith('/v1')) {
      path = '$path/messages';
    }
    return u.replace(path: path).toString();
  }

  /// The Chat Completions address for an OpenAI-style base or full URL:
  /// a bare host gets /v1/chat/completions, a base (…/v1, …/openai,
  /// …/api/v1) gets /chat/completions, and a full …/chat/completions URL is
  /// kept. Local addresses default to http.
  static String chatCompletionsUrl(String typed) {
    var e = typed.trim();
    if (e.isEmpty) return e;
    if (!e.contains('://')) {
      final local = RegExp(r'^(localhost|127\.|10\.|192\.168\.|172\.(1[6-9]|2\d|3[01])\.)').hasMatch(e);
      e = '${local ? 'http' : 'https'}://$e';
    }
    final u = Uri.tryParse(e);
    if (u == null || u.host.isEmpty) return e;
    var path = u.path.replaceAll(RegExp(r'/+$'), '');
    if (path.endsWith('/chat/completions')) return u.replace(path: path).toString();
    if (path.isEmpty) path = '/v1';
    return u.replace(path: '$path/chat/completions').toString();
  }

  Map<String, dynamic> toJson() => {
        'provider': provider.key,
        'keys': keys,
        'models': models,
        'endpoints': endpoints,
        'webSearch': webSearch,
        'showButton': showButton,
      };

  factory AiSettings.fromJson(Map<String, dynamic> j) {
    final s = AiSettings(
      provider: AiProvider.byKey(j['provider'] as String?),
      webSearch: j['webSearch'] as bool? ?? true,
      showButton: j['showButton'] as bool? ?? true,
    );
    Map<String, String> strings(Object? m) =>
        m is Map ? {for (final e in m.entries) '${e.key}': '${e.value}'} : <String, String>{};
    s.keys.addAll(strings(j['keys']));
    s.models.addAll(strings(j['models']));
    s.endpoints.addAll(strings(j['endpoints']));
    // Settings from before providers existed were all Anthropic.
    final a = AiProvider.anthropic.key;
    if ((j['apiKey'] as String? ?? '').isNotEmpty) s.keys.putIfAbsent(a, () => j['apiKey'] as String);
    if ((j['model'] as String? ?? '').isNotEmpty) s.models.putIfAbsent(a, () => j['model'] as String);
    if ((j['endpoint'] as String? ?? '').isNotEmpty) s.endpoints.putIfAbsent(a, () => j['endpoint'] as String);
    return s;
  }

  static AiSettings? _cached;

  /// Tests: use [s] instead of reading the settings file.
  static void useForTesting(AiSettings s) => _cached = s;

  static Future<AiSettings> load() async {
    if (_cached != null) return _cached!;
    try {
      final raw = await impl.readAiSettings();
      _cached = raw == null ? AiSettings() : AiSettings.fromJson(jsonDecode(raw) as Map<String, dynamic>);
    } catch (_) {
      _cached = AiSettings();
    }
    return _cached!;
  }

  Future<void> save() async {
    _cached = this;
    await impl.writeAiSettings(jsonEncode(toJson()));
  }

  /// Model ids the provider offers (its `/models` list), for the picker.
  /// Anthropic's list comes from its own `/v1/models`.
  Future<List<String>> fetchModels({http.Client? client}) async {
    final c = client ?? http.Client();
    try {
      final Uri uri;
      final headers = <String, String>{};
      if (provider == AiProvider.anthropic) {
        final m = Uri.parse(url);
        uri = m.replace(path: m.path.replaceAll(RegExp(r'/messages$'), '/models'));
        headers['anthropic-version'] = '2023-06-01';
        headers['anthropic-dangerous-direct-browser-access'] = 'true';
        if (apiKey.trim().isNotEmpty) headers['x-api-key'] = apiKey.trim();
      } else {
        uri = Uri.parse('$openAiBase/models');
        if (apiKey.trim().isNotEmpty) headers['authorization'] = 'Bearer ${apiKey.trim()}';
      }
      final res = await c.get(uri, headers: headers).timeout(const Duration(seconds: 20));
      if (res.statusCode == 401) throw AiHelpException('The API key was rejected.');
      if (res.statusCode != 200) throw AiHelpException('Couldn\'t list models (HTTP ${res.statusCode}).');
      final json = jsonDecode(utf8.decode(res.bodyBytes));
      final data = (json is Map ? json['data'] ?? json['models'] : json) as List? ?? const [];
      final ids = [
        for (final m in data)
          if (m is Map && (m['id'] ?? m['name']) != null) '${m['id'] ?? m['name']}'.replaceFirst('models/', ''),
      ]..sort();
      return ids;
    } on AiHelpException {
      rethrow;
    } catch (_) {
      throw AiHelpException('Couldn\'t reach ${Uri.tryParse(url)?.host ?? url} to list models.');
    } finally {
      if (client == null) c.close();
    }
  }
}

class AiSource {
  const AiSource(this.title, this.url);
  final String title;
  final String url;
}

/// One message in the help conversation, as shown to the player.
class AiTurn {
  AiTurn.user(this.text, {this.image}) : fromUser = true, sources = const [];
  AiTurn.assistant(this.text, this.sources) : fromUser = false, image = null;

  final bool fromUser;
  final String text;
  final Uint8List? image;
  final List<AiSource> sources;
}

class AiHelpException implements Exception {
  AiHelpException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// A conversation about one game. Lives as long as the game screen, so
/// follow-up questions ("I beat the guitarist, now what?") keep the context.
class AiHelpSession {
  AiHelpSession({required this.title, required this.console, http.Client? client}) : _client = client ?? http.Client();

  final String title;
  final Console console;
  final http.Client _client;

  /// What the player sees.
  final List<AiTurn> turns = [];

  /// What the API sees: the full messages, including the search results the
  /// API asks to be sent back unchanged on later turns.
  final List<Map<String, dynamic>> _messages = [];

  String _system(AiSettings s) => '''
You are the game guide built into RomRunner, a retro game emulator. The player is playing "$title" on the ${console.fullName}. They paused the game and are asking for help; when a screenshot is attached it is exactly what is on their game screen right now.

- Work out where they are from the screenshot (area, menu, battle, puzzle) and help them get past what is stopping them.
- Be brief: they read this on a phone or TV over the paused game. A sentence of context, then short numbered steps. Bold the names of places, characters and items.
- Name buttons as on the original ${console.name} controller, and directions as up/down/left/right on screen.
- Don't spoil more than the question needs; give more if they ask.
- If the screenshot doesn't show enough to be sure, say what you see and ask one short question.
${s.searches ? '- Use web search to check a walkthrough or wiki when you aren\'t certain of the details for this exact game and version.' : '- If you aren\'t sure of the details for this exact game and version, say so rather than guessing.'}''';

  /// Sends [question], with [screenshot] (PNG) when given, and returns the answer.
  Future<AiTurn> ask(String question, {Uint8List? screenshot}) async {
    final settings = await AiSettings.load();
    if (!settings.configured) {
      throw AiHelpException(settings.provider == AiProvider.custom
          ? 'Set the server address and model in Settings → AI help.'
          : 'Add your ${settings.provider.company} API key in Settings → AI help.');
    }
    // Text-only models (DeepSeek) can't take the picture.
    final image = settings.provider.vision ? screenshot : null;
    turns.add(AiTurn.user(question, image: image));
    _messages.add({
      'role': 'user',
      'content': [
        if (image != null)
          {
            'type': 'image',
            'source': {'type': 'base64', 'media_type': 'image/png', 'data': base64Encode(image)},
          },
        {'type': 'text', 'text': question},
      ],
    });
    try {
      final answer = settings.provider.openAiCompatible ? await _completeOpenAi(settings) : await _complete(settings);
      turns.add(answer);
      return answer;
    } catch (_) {
      // Leave the conversation as it was so the player can just ask again.
      _messages.removeLast();
      turns.removeLast();
      rethrow;
    }
  }

  /// POSTs [body] and returns the status and decoded JSON, turning network
  /// trouble into readable messages.
  Future<(int, Map<String, dynamic>)> _post(String url, Map<String, String> headers, Map<String, dynamic> body) async {
    final host = Uri.parse(url).host;
    final http.Response res;
    try {
      res = await _client
          .post(Uri.parse(url), headers: {'content-type': 'application/json', ...headers}, body: jsonEncode(body))
          .timeout(const Duration(seconds: 120));
    } on TimeoutException {
      throw AiHelpException('Connection to $host timed out. Check your connection and retry.');
    } on Exception catch (e) {
      final detail = e.toString().toLowerCase();
      if (detail.contains('failed host lookup') || detail.contains('no address associated with hostname')) {
        throw AiHelpException('Could not find $host. Check your internet connection and DNS settings, then retry.');
      }
      if (host == 'localhost' || host.startsWith('127.') || host.startsWith('192.168.') || host.startsWith('10.')) {
        throw AiHelpException('Nothing answered at $url. Is the server running, and reachable from this device?');
      }
      throw AiHelpException('Could not connect to $host. Check your connection and retry.');
    }
    try {
      final json = jsonDecode(utf8.decode(res.bodyBytes));
      return (res.statusCode, json is Map<String, dynamic> ? json : <String, dynamic>{'data': json});
    } catch (_) {
      if (res.statusCode == 404) {
        throw AiHelpException('Nothing answers at $url. In Settings → AI help, clear Custom endpoint '
            '(empty uses the provider\'s own API), or enter the full address of your proxy.');
      }
      throw AiHelpException('Unexpected reply from $host (HTTP ${res.statusCode}).');
    }
  }

  Future<AiTurn> _complete(AiSettings s) async {
    final text = StringBuffer();
    final sources = <String, AiSource>{};
    // A long search can end a response with "pause_turn": send the partial
    // answer back and let it continue.
    final pending = <Map<String, dynamic>>[];
    for (var round = 0; round < 4; round++) {
      final (status, json) = await _post(
        s.url,
        {
          'anthropic-version': '2023-06-01',
          if (s.apiKey.trim().isNotEmpty) 'x-api-key': s.apiKey.trim(),
          // Lets the web build call the API from the browser.
          'anthropic-dangerous-direct-browser-access': 'true',
        },
        {
          'model': s.model,
          'max_tokens': 1500,
          'system': _system(s),
          'messages': [..._messages, ...pending],
          if (s.searches)
            'tools': [
              {'type': 'web_search_20250305', 'name': 'web_search', 'max_uses': 3},
            ],
        },
      );
      if (status != 200) throw AiHelpException(_errorText(status, json, s));

      final content = (json['content'] as List? ?? const []).cast<Map<String, dynamic>>();
      for (final block in content) {
        if (block['type'] == 'text') {
          text.write(block['text'] as String? ?? '');
          for (final c in (block['citations'] as List? ?? const []).cast<Map<String, dynamic>>()) {
            final url = c['url'] as String?;
            if (url != null) sources[url] = AiSource(c['title'] as String? ?? Uri.parse(url).host, url);
          }
        }
      }
      pending.add({'role': 'assistant', 'content': content});
      if (json['stop_reason'] != 'pause_turn') break;
    }
    // Keep the whole assistant turn for follow-ups (continuations merged).
    _messages.add({
      'role': 'assistant',
      'content': [for (final m in pending) ...(m['content'] as List)],
    });
    final answer = text.toString().trim();
    if (answer.isEmpty) throw AiHelpException('No answer came back. Try asking again.');
    return AiTurn.assistant(answer, sources.values.toList());
  }

  /// OpenAI Chat Completions format: OpenAI, Gemini, Grok, Kimi, DeepSeek,
  /// OpenRouter, Ollama and compatible servers. The conversation is rebuilt
  /// from [turns] each time, so switching provider mid-game still works.
  Future<AiTurn> _completeOpenAi(AiSettings s) async {
    final p = s.provider;
    final messages = <Map<String, dynamic>>[
      {'role': 'system', 'content': _system(s)},
      for (final t in turns)
        if (t.fromUser)
          {
            'role': 'user',
            'content': [
              if (t.image != null && p.vision)
                {
                  'type': 'image_url',
                  'image_url': {'url': 'data:image/png;base64,${base64Encode(t.image!)}'},
                },
              {'type': 'text', 'text': t.text},
            ],
          }
        else
          {'role': 'assistant', 'content': t.text},
    ];
    final (status, json) = await _post(
      s.url,
      {
        if (s.apiKey.trim().isNotEmpty) 'authorization': 'Bearer ${s.apiKey.trim()}',
        if (p == AiProvider.openrouter) ...{'x-title': 'RomRunner', 'http-referer': 'https://migtam628.github.io/RomRunner/'},
      },
      {
        'model': s.model,
        'messages': messages,
        // OpenAI's reasoning models only take max_completion_tokens, and
        // spend part of it thinking.
        if (p == AiProvider.openai) 'max_completion_tokens': 4000 else 'max_tokens': 1500,
        if (p == AiProvider.openrouter && s.searches)
          'plugins': [
            {'id': 'web', 'max_results': 3},
          ],
      },
    );
    if (status != 200) throw AiHelpException(_errorText(status, json, s));

    final choices = json['choices'] as List? ?? const [];
    final message = choices.isEmpty ? null : (choices.first as Map)['message'] as Map?;
    final raw = message?['content'];
    final text = raw is String
        ? raw
        : raw is List
            ? raw.whereType<Map>().map((b) => b['text'] ?? '').join()
            : '';
    final sources = <String, AiSource>{};
    for (final a in (message?['annotations'] as List? ?? const []).whereType<Map>()) {
      final c = (a['url_citation'] ?? a) as Map;
      final url = c['url'] as String?;
      if (url != null) sources[url] = AiSource(c['title'] as String? ?? Uri.parse(url).host, url);
    }
    // Some reasoning models wrap their thinking in <think> tags.
    final answer = text.replaceAll(RegExp(r'<think>[\s\S]*?</think>'), '').trim();
    if (answer.isEmpty) throw AiHelpException('No answer came back. Try asking again.');
    return AiTurn.assistant(answer, sources.values.toList());
  }

  static String _errorText(int status, Map<String, dynamic> json, AiSettings s) {
    final err = json['error'];
    final msg = (err is Map ? err['message'] : err is String ? err : null) as String?;
    return switch (status) {
      401 => 'The ${s.provider.company} API key was rejected. Check it in Settings → AI help.',
      404 => 'The API doesn\'t know that model${msg != null ? ' ($msg)' : ''}. Pick another model in Settings → AI help.',
      403 => 'This API key isn\'t allowed to use that model or feature${msg != null ? ': $msg' : '.'}',
      429 => 'Rate limit or credit limit reached. Wait a moment, or check your ${s.provider.company} account.',
      529 || 503 => '${s.provider.label} is busy right now. Try again in a moment.',
      _ => msg ?? 'Request failed (HTTP $status).',
    };
  }

  void dispose() => _client.close();
}
