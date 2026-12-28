import 'package:flutter/material.dart';

import '../services/ai_help.dart';

/// Settings → AI help: the provider, its API key and model, web search, the
/// on-screen button and an optional custom endpoint or local server.
class AiSettingsSection extends StatefulWidget {
  const AiSettingsSection({super.key});

  @override
  State<AiSettingsSection> createState() => _AiSettingsSectionState();
}

class _AiSettingsSectionState extends State<AiSettingsSection> {
  AiSettings? _s;

  @override
  void initState() {
    super.initState();
    AiSettings.load().then((s) {
      if (mounted) setState(() => _s = s);
    });
  }

  Future<void> _update(void Function(AiSettings s) change) async {
    final s = _s!;
    change(s);
    await s.save();
    if (mounted) setState(() {});
  }

  Future<String?> _edit(String title, String initial, {String? hint, bool secret = false, String? help}) {
    final c = TextEditingController(text: initial);
    return showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              controller: c,
              autofocus: true,
              obscureText: secret,
              autocorrect: false,
              decoration: InputDecoration(hintText: hint, border: const OutlineInputBorder()),
              onSubmitted: (v) => Navigator.of(ctx).pop(v),
            ),
            if (help != null) ...[
              const SizedBox(height: 8),
              Text(help, style: Theme.of(ctx).textTheme.bodySmall),
            ],
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.of(ctx).pop(c.text), child: const Text('Save')),
        ],
      ),
    );
  }

  static String _masked(String key) =>
      key.length <= 12 ? '•' * key.length : '${key.substring(0, 7)}…${key.substring(key.length - 4)}';

  Future<void> _pickProvider() async {
    final s = _s!;
    final picked = await showModalBottomSheet<AiProvider>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            for (final p in AiProvider.values)
              ListTile(
                leading: _ProviderBadge(p),
                title: Text(p.label),
                subtitle: Text([
                  p.company,
                  if (!p.vision) 'text only',
                  if (p.webSearch) 'web search',
                  if (s.keys.containsKey(p.key)) 'key saved',
                ].join(' · ')),
                trailing: p == s.provider ? const Icon(Icons.check_rounded) : null,
                onTap: () => Navigator.of(ctx).pop(p),
              ),
          ],
        ),
      ),
    );
    if (picked != null) await _update((s) => s.provider = picked);
  }

  Future<void> _pickModel() async {
    final s = _s!;
    final p = s.provider;
    List<String>? fetched;
    String? fetchError;
    var loading = false;
    final id = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheet) => SafeArea(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(ctx).height * 0.8),
            child: ListView(
              shrinkWrap: true,
              children: [
                for (final m in p.models)
                  ListTile(
                    title: Text(m.$2),
                    subtitle: Text('${m.$3} · ${m.$1}'),
                    trailing: m.$1 == s.model ? const Icon(Icons.check_rounded) : null,
                    onTap: () => Navigator.of(ctx).pop(m.$1),
                  ),
                ListTile(
                  leading: const Icon(Icons.edit_outlined),
                  title: const Text('Type a model id…'),
                  subtitle: Text(p.models.any((m) => m.$1 == s.model) || s.model.isEmpty ? 'Any model the provider offers' : 'Current: ${s.model}'),
                  onTap: () async {
                    final v = await _edit('Model id', s.model, hint: p.defaultModel.isEmpty ? 'model-name' : p.defaultModel);
                    if (ctx.mounted && v != null && v.trim().isNotEmpty) Navigator.of(ctx).pop(v.trim());
                  },
                ),
                ListTile(
                  leading: loading
                      ? const SizedBox(width: 24, height: 24, child: CircularProgressIndicator(strokeWidth: 2))
                      : const Icon(Icons.cloud_download_outlined),
                  title: Text('Load the list from ${p.label}'),
                  subtitle: Text(fetchError ?? (fetched == null ? 'Shows every model your key can use' : '${fetched!.length} models')),
                  onTap: loading || !s.configured
                      ? null
                      : () async {
                          setSheet(() => loading = true);
                          try {
                            fetched = await s.fetchModels();
                            fetchError = null;
                          } on AiHelpException catch (e) {
                            fetchError = e.message;
                          }
                          if (ctx.mounted) setSheet(() => loading = false);
                        },
                ),
                if (fetched != null)
                  for (final m in fetched!)
                    ListTile(
                      dense: true,
                      title: Text(m),
                      trailing: m == s.model ? const Icon(Icons.check_rounded) : null,
                      onTap: () => Navigator.of(ctx).pop(m),
                    ),
              ],
            ),
          ),
        ),
      ),
    );
    if (id != null) await _update((s) => s.model = id);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final s = _s;
    if (s == null) return const SizedBox.shrink();
    final p = s.provider;
    final muted = theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant);
    final local = p == AiProvider.ollama || p == AiProvider.custom;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('AI help', style: theme.textTheme.titleMedium),
        const SizedBox(height: 8),
        Text(
          'Stuck in a game? Tap ✨ (or press F2) and the AI looks at the paused screen and tells you where to go '
          'or how to get past it. Pick Claude, ChatGPT, Gemini, Grok, Kimi, DeepSeek, OpenRouter or a local '
          'model. It uses your own API key, which stays on this device; each question costs a fraction of a '
          'cent to a few cents (local models are free).',
          style: muted,
        ),
        const SizedBox(height: 8),
        Card(
          margin: EdgeInsets.zero,
          child: Column(
            children: [
              ListTile(
                leading: _ProviderBadge(p),
                title: const Text('AI provider'),
                subtitle: Text('${p.label} · ${p.company}'),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: _pickProvider,
              ),
              if (p.needsKey || p == AiProvider.custom)
                ListTile(
                  leading: const Icon(Icons.key_rounded),
                  title: Text('${p == AiProvider.custom ? 'Server' : p.company} API key'),
                  subtitle: Text(s.apiKey.isEmpty
                      ? (p.keyUrl.isEmpty ? 'Optional' : 'Not set: get one at ${Uri.parse(p.keyUrl).host}')
                      : _masked(s.apiKey)),
                  trailing: s.apiKey.isEmpty
                      ? null
                      : IconButton(
                          tooltip: 'Remove key',
                          icon: const Icon(Icons.delete_outline),
                          onPressed: () => _update((s) => s.apiKey = ''),
                        ),
                  onTap: () async {
                    final v = await _edit('${p.label} API key', '', hint: p.keyHint, secret: true);
                    if (v != null && v.trim().isNotEmpty) await _update((s) => s.apiKey = v.trim());
                  },
                ),
              ListTile(
                leading: const Icon(Icons.psychology_outlined),
                title: const Text('Model'),
                subtitle: Text(s.model.isEmpty ? 'Not set' : AiSettings.modelName(s.model, p)),
                onTap: _pickModel,
              ),
              if (!p.vision)
                ListTile(
                  leading: const Icon(Icons.hide_image_outlined),
                  title: const Text('Text only'),
                  subtitle: Text('${p.label} can\'t see images, so the screenshot isn\'t sent. Describe where you are.'),
                ),
              SwitchListTile(
                secondary: const Icon(Icons.travel_explore_rounded),
                title: const Text('Search the web for guides'),
                subtitle: Text(p.webSearch
                    ? 'More accurate for specific games; answers list their sources'
                    : 'Available with Claude and OpenRouter'),
                value: s.webSearch && p.webSearch,
                onChanged: p.webSearch ? (v) => _update((s) => s.webSearch = v) : null,
              ),
              SwitchListTile(
                secondary: const Icon(Icons.auto_awesome),
                title: const Text('Show the help button while playing'),
                subtitle: const Text('Help is also in the pause menu'),
                value: s.showButton,
                onChanged: (v) => _update((s) => s.showButton = v),
              ),
              ListTile(
                leading: const Icon(Icons.dns_outlined),
                title: Text(local ? 'Server address' : 'Custom endpoint (advanced)'),
                subtitle: Text(s.endpoint.isEmpty ? (p.baseUrl.isEmpty ? 'Not set' : p.baseUrl) : s.endpoint),
                onTap: () async {
                  final v = await _edit(local ? 'Server address' : 'Custom endpoint', s.endpoint,
                      hint: p == AiProvider.anthropic ? 'https://…/v1/messages' : (p.baseUrl.isEmpty ? 'http://192.168.1.20:8000/v1' : p.baseUrl),
                      help: switch (p) {
                        AiProvider.anthropic => 'A server that speaks the Anthropic Messages API, e.g. your own proxy that '
                            'adds the API key so it doesn\'t have to be on each device. Leave empty for Anthropic.',
                        AiProvider.ollama => 'Where Ollama runs. On a phone or TV use your computer\'s address, e.g. '
                            'http://192.168.1.20:11434, and start Ollama with OLLAMA_HOST=0.0.0.0.',
                        AiProvider.custom => 'Any server with an OpenAI-compatible /v1/chat/completions API: LM Studio, '
                            'vLLM, LiteLLM, a cloud gateway or your own proxy.',
                        _ => 'An OpenAI-compatible proxy or gateway to use instead of ${p.company}\'s API. '
                            'Leave empty for ${p.baseUrl}.',
                      });
                  if (v != null) await _update((s) => s.endpoint = v.trim());
                },
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// A small coloured initial for each provider (no third-party logos).
class _ProviderBadge extends StatelessWidget {
  const _ProviderBadge(this.p);
  final AiProvider p;

  static const _colors = {
    AiProvider.anthropic: Color(0xFFD97757),
    AiProvider.openai: Color(0xFF10A37F),
    AiProvider.gemini: Color(0xFF4F8DF7),
    AiProvider.xai: Color(0xFF9AA0A6),
    AiProvider.moonshot: Color(0xFF6C5CE7),
    AiProvider.deepseek: Color(0xFF4D6BFE),
    AiProvider.openrouter: Color(0xFF8B5CF6),
    AiProvider.ollama: Color(0xFFE0E0E0),
    AiProvider.custom: Color(0xFF607D8B),
  };

  @override
  Widget build(BuildContext context) {
    final c = _colors[p]!;
    return CircleAvatar(
      radius: 16,
      backgroundColor: c.withValues(alpha: 0.18),
      child: Text(p.label.substring(0, 1), style: TextStyle(color: c, fontWeight: FontWeight.w700)),
    );
  }
}
