import 'dart:io';

import 'package:drc_production/production_app.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'bundled_character_portrait.dart';
import 'health_connect_sleep_card.dart';
import 'invite_advice.dart';

const _storage = MethodChannel('drc/invite_connection');
final _tokenSyntax = RegExp(r'^[a-zA-Z0-9_-]{1,128}$');

Uri? _parseOrigin(String input) {
  final value = input.trim();
  if (RegExp(r'[\s\\]').hasMatch(value)) return null;
  final uri = Uri.tryParse(value);
  if (uri == null ||
      uri.scheme != 'https' ||
      uri.host.isEmpty ||
      uri.authority.contains('@') ||
      uri.port < 1 ||
      uri.port > 65535 ||
      (uri.path.isNotEmpty && uri.path != '/') ||
      uri.hasQuery ||
      uri.hasFragment) {
    return null;
  }
  return uri.replace(path: '');
}

class InviteConnectionApp extends StatefulWidget {
  const InviteConnectionApp({
    super.key,
    this.defaultOrigin,
    required this.createClient,
  });

  final Uri? defaultOrigin;
  final InviteAdviceClient Function(Uri endpoint) createClient;

  @override
  State<InviteConnectionApp> createState() => _InviteConnectionAppState();
}

class _InviteConnectionAppState extends State<InviteConnectionApp> {
  Uri? _origin;
  String _token = '';
  int _revision = 0;
  bool _loaded = false;

  @override
  void initState() {
    super.initState();
    _restore();
  }

  Future<void> _restore() async {
    Uri? origin;
    try {
      final saved = await _storage.invokeMethod<String>('readOrigin');
      origin = saved == null ? widget.defaultOrigin : _parseOrigin(saved);
    } on PlatformException {
      // The app remains available with on-device advice.
    } on MissingPluginException {
      // The app remains available with on-device advice.
    }
    if (!mounted) return;
    setState(() {
      _origin = origin;
      _loaded = true;
    });
  }

  Future<void> _save(Uri? origin, String token) async {
    await _storage.invokeMethod<void>('writeOrigin', origin?.toString() ?? '');
    if (!mounted || (origin == _origin && token == _token)) return;
    setState(() {
      _origin = origin;
      _token = token;
      _revision++;
    });
  }

  @override
  Widget build(BuildContext context) {
    final origin = _origin;
    final token = _token;
    final client = origin != null && token.isNotEmpty
        ? widget.createClient(origin.replace(path: '/v1/advice'))
        : null;
    return ProductionApp(
      key: ValueKey(_revision),
      journeyHeader: const HealthConnectSleepCard(),
      characterPortrait: buildBundledCharacterPortrait,
      connectionSettings: !_loaded
          ? null
          : (_) =>
                _ConnectionSettings(origin: origin, token: token, save: _save),
      onlineAdvice: client == null
          ? null
          : (
              generate: (mood, character) => client.generate(
                mood: mood,
                character: character,
                token: token,
              ),
              settings: const Text('生成すると、気分とキャラクターを設定済みのサーバーへ送信します。'),
            ),
    );
  }
}

class _ConnectionSettings extends StatefulWidget {
  const _ConnectionSettings({
    required this.origin,
    required this.token,
    required this.save,
  });

  final Uri? origin;
  final String token;
  final Future<void> Function(Uri?, String) save;

  @override
  State<_ConnectionSettings> createState() => _ConnectionSettingsState();
}

class _ConnectionSettingsState extends State<_ConnectionSettings> {
  late final _url = TextEditingController(text: widget.origin?.toString());
  late final _token = TextEditingController(text: widget.token);
  Uri? _draftOrigin;
  bool _busy = false;
  String? _status;

  @override
  void initState() {
    super.initState();
    _draftOrigin = widget.origin;
  }

  void _urlChanged(String value) {
    final next = _parseOrigin(value);
    if (next != _draftOrigin) _token.clear();
    setState(() {
      _draftOrigin = next;
      _status = null;
    });
  }

  Future<void> _check() async {
    final origin = _draftOrigin;
    if (origin == null) return;
    setState(() {
      _busy = true;
      _status = null;
    });
    final client = HttpClient()..findProxy = (_) => 'DIRECT';
    var reachable = false;
    try {
      reachable = await (() async {
        final request = await client.getUrl(origin.replace(path: '/health'));
        request.followRedirects = false;
        return (await request.close()).statusCode == HttpStatus.ok;
      })().timeout(const Duration(seconds: 15));
    } catch (_) {
      // Treat network and TLS errors as a failed connection check.
    } finally {
      client.close(force: true);
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      _status = reachable
          ? 'サーバーに接続できました。招待の有効性は生成時に確認します。'
          : 'サーバーに接続できませんでした。URL とサーバーの状態を確認してください。';
    });
  }

  Future<void> _save({bool clear = false}) async {
    final token = clear ? '' : _token.text.trim();
    if (!clear && token.isNotEmpty && !_tokenSyntax.hasMatch(token)) {
      setState(() => _status = '招待トークンの形式を確認してください。');
      return;
    }
    setState(() => _busy = true);
    try {
      await widget.save(clear ? null : _draftOrigin, token);
    } catch (_) {
      if (mounted) {
        setState(() {
          _busy = false;
          _status = '接続設定を保存できませんでした。';
        });
      }
      return;
    }
    if (mounted) Navigator.of(context).pop();
  }

  @override
  void dispose() {
    _url.dispose();
    _token.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('HTTPS 接続設定')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(20),
          children: [
            TextField(
              controller: _url,
              enabled: !_busy,
              keyboardType: TextInputType.url,
              autocorrect: false,
              decoration: const InputDecoration(
                labelText: 'Backend の HTTPS URL',
                hintText: 'https://example.com',
              ),
              onChanged: _urlChanged,
            ),
            const SizedBox(height: 16),
            TextField(
              controller: _token,
              enabled: !_busy && _draftOrigin != null,
              obscureText: true,
              autocorrect: false,
              enableSuggestions: false,
              enableIMEPersonalizedLearning: false,
              decoration: const InputDecoration(
                labelText: '招待トークン',
                helperText: 'このサーバーで発行したトークンを入力します。',
              ),
            ),
            const SizedBox(height: 16),
            if (_status case final status?)
              Semantics(liveRegion: true, child: Text(status)),
            OutlinedButton(
              onPressed: _busy || _draftOrigin == null ? null : _check,
              child: const Text('接続確認'),
            ),
            FilledButton(
              onPressed: _busy || _draftOrigin == null ? null : () => _save(),
              child: const Text('保存'),
            ),
            TextButton(
              onPressed: _busy ? null : () => _save(clear: true),
              child: const Text('設定解除'),
            ),
          ],
        ),
      ),
    );
  }
}
