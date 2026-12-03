import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drc_production/components/production_daily_advice.dart';
import 'package:drc_production/core/production_character.dart';
import 'package:drc_production/core/production_mood.dart';
import 'package:drc_production/production_app.dart';
import 'package:flutter/material.dart';

import 'bundled_character_portrait.dart';
import 'debug_advice_playback.dart';
import 'health_connect_sleep_card.dart';

typedef InviteAdviceHttpResponse = ({int status, String body});
typedef InviteAdviceTransport =
    Future<InviteAdviceHttpResponse> Function(
      Uri endpoint,
      Map<String, String> headers,
      String body,
    );
typedef InviteAdviceAudioControls =
    Widget Function(ProductionCharacter character, String voiceRef);
typedef InviteAdviceConversationControls =
    Widget Function(
      ProductionCharacter character,
      String adviceRef,
      Widget? audioControls,
    );
typedef InviteBetaControls =
    Widget Function(
      ProductionCharacter character,
      String adviceRef,
      bool voiceAvailable,
      String token,
    );

class InviteAdviceClient {
  const InviteAdviceClient({
    required this.endpoint,
    this.transport,
    this.audioControls,
    this.conversationControls,
    this.betaControls,
    this.sleepEndpoint,
  });

  final Uri endpoint;
  final InviteAdviceTransport? transport;
  final InviteAdviceAudioControls? audioControls;
  final InviteAdviceConversationControls? conversationControls;
  final InviteBetaControls? betaControls;
  final Uri? sleepEndpoint;
  static const _maxResponseBytes = 4096;
  static final _voiceRefPattern = RegExp(r'^[A-Za-z0-9_-]{32}$');

  Future<ProductionGeneratedAdvice> generate({
    required ProductionMood mood,
    required ProductionCharacter character,
    required String token,
    int? totalSleepMinutes,
  }) async {
    final beta = betaControls;
    final useSleep =
        totalSleepMinutes != null &&
        totalSleepMinutes >= 1 &&
        totalSleepMinutes <= 1440 &&
        (sleepEndpoint != null || beta != null);
    final send =
        transport ??
        (endpoint, headers, body) =>
            post(endpoint, headers, body, readQuotaBody: true);
    final InviteAdviceHttpResponse reply;
    try {
      reply = await send(
        useSleep && beta == null && conversationControls == null
            ? sleepEndpoint!
            : endpoint,
        {
          HttpHeaders.authorizationHeader: 'Bearer $token',
          HttpHeaders.contentTypeHeader: 'application/json; charset=utf-8',
          if (beta != null) 'X-DRC-Advice-Expression': '1',
        },
        jsonEncode({
          'mood': productionMoodOptionFor(mood).code,
          'character_id': productionCharacterOptionFor(character).characterId,
          if (useSleep) 'total_sleep_minutes': totalSleepMinutes,
        }),
      );
    } on TimeoutException {
      throw ProductionAdviceFailure.connection;
    } on SocketException {
      throw ProductionAdviceFailure.connection;
    } on TlsException {
      throw ProductionAdviceFailure.connection;
    }
    switch (reply.status) {
      case HttpStatus.ok:
        break;
      case HttpStatus.unauthorized:
        throw ProductionAdviceFailure.authentication;
      case HttpStatus.tooManyRequests:
        throw _quotaFailure(reply.body);
      case HttpStatus.serviceUnavailable:
        throw ProductionAdviceFailure.unavailable;
      default:
        throw const HttpException('Invite advice request failed');
    }

    final value = jsonDecode(reply.body);
    final voice = audioControls;
    final conversation = conversationControls;
    final fields = conversation != null || beta != null
        ? 3
        : voice != null || useSleep
        ? 2
        : 1;
    if (value is Map<String, dynamic> &&
        value.length ==
            fields +
                (beta != null && value.containsKey('expression_tag') ? 1 : 0) &&
        value['message'] is String) {
      final message = (value['message'] as String).trim();
      final ref = value['voice_ref'];
      final adviceRef = value['advice_ref'];
      if (beta != null) {
        final voiceAvailable = value['voice_available'];
        final expression = value['expression_tag'];
        if (message.isNotEmpty &&
            message.runes.length <= 240 &&
            adviceRef is String &&
            _voiceRefPattern.hasMatch(adviceRef) &&
            voiceAvailable is bool &&
            (expression == null || expression is String)) {
          return (
            message: message,
            resultControls: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                DebugAdviceExpression(character, expression as String?),
                beta(character, adviceRef, voiceAvailable, token),
              ],
            ),
          );
        }
        throw const FormatException('Invalid invite beta advice response');
      }
      final validReference =
          fields == 1 ||
          (value.containsKey('voice_ref') &&
              (ref == null || ref is String && _voiceRefPattern.hasMatch(ref)));
      final validAdviceRef =
          conversation == null ||
          adviceRef is String && _voiceRefPattern.hasMatch(adviceRef);
      if (message.isNotEmpty &&
          message.runes.length <= 240 &&
          validReference &&
          validAdviceRef) {
        final audio = ref is String ? voice?.call(character, ref) : null;
        return (
          message: message,
          resultControls: conversation == null
              ? audio
              : conversation(character, adviceRef as String, audio),
        );
      }
    }
    throw const FormatException('Invalid invite advice response');
  }

  static ProductionAdviceFailure _quotaFailure(String body) {
    if (body.isEmpty ||
        body.length > _maxResponseBytes ||
        utf8.encode(body).length > _maxResponseBytes) {
      return ProductionAdviceFailure.quota;
    }
    try {
      return switch (jsonDecode(body)) {
        {'detail': 'user_quota_exceeded'} => ProductionAdviceFailure.userQuota,
        {'detail': 'global_quota_exceeded'} =>
          ProductionAdviceFailure.globalQuota,
        _ => ProductionAdviceFailure.quota,
      };
    } on FormatException {
      return ProductionAdviceFailure.quota;
    }
  }

  static Future<InviteAdviceHttpResponse> post(
    Uri endpoint,
    Map<String, String> headers,
    String body, {
    bool readQuotaBody = false,
  }) async {
    const timeout = Duration(seconds: 15);
    final client = HttpClient()
      ..connectionTimeout = timeout
      ..findProxy = (_) => 'DIRECT';
    try {
      return await _send(
        client,
        endpoint,
        headers,
        body,
        readQuotaBody: readQuotaBody,
      ).timeout(timeout);
    } finally {
      client.close(force: true);
    }
  }

  static Future<InviteAdviceHttpResponse> _send(
    HttpClient client,
    Uri endpoint,
    Map<String, String> headers,
    String body, {
    required bool readQuotaBody,
  }) async {
    final request = await client.postUrl(endpoint);
    request.followRedirects = false;
    request.persistentConnection = false;
    headers.forEach(request.headers.set);
    request.add(utf8.encode(body));
    final response = await request.close();
    final status = response.statusCode;
    final isQuota = readQuotaBody && status == HttpStatus.tooManyRequests;
    if (status != HttpStatus.ok && !isQuota) {
      return (status: status, body: '');
    }
    final bytes = <int>[];
    await for (final chunk in response) {
      if (bytes.length + chunk.length > _maxResponseBytes) {
        if (isQuota) return (status: status, body: '');
        throw const FormatException('Invite advice response is too large');
      }
      bytes.addAll(chunk);
    }
    try {
      return (status: status, body: utf8.decode(bytes));
    } on FormatException {
      if (isQuota) return (status: status, body: '');
      rethrow;
    }
  }
}

class InviteAdviceApp extends StatefulWidget {
  const InviteAdviceApp({
    super.key,
    required this.client,
    this.tokenLabel = '招待トークン',
    this.initiallyShowToken = false,
  });

  final InviteAdviceClient client;
  final String tokenLabel;
  final bool initiallyShowToken;

  @override
  State<InviteAdviceApp> createState() => _InviteAdviceAppState();
}

class _InviteAdviceAppState extends State<InviteAdviceApp> {
  final _token = TextEditingController();
  late bool _showToken = widget.initiallyShowToken;
  static final _tokenSyntax = RegExp(r'^[a-zA-Z0-9_-]{1,128}$');
  ProductionAdviceGenerator? _generateOnline;
  int? _actualSleepMinutes;
  bool _includeSleep = false;

  void _updateToken(String value) {
    final token = value.trim();
    setState(() {
      _generateOnline = _tokenSyntax.hasMatch(token)
          ? (mood, character) => widget.client.generate(
              mood: mood,
              character: character,
              token: token,
              totalSleepMinutes: _includeSleep ? _actualSleepMinutes : null,
            )
          : null;
    });
  }

  void _updateSleepMinutes(int? minutes) {
    if (_actualSleepMinutes == minutes) return;
    _actualSleepMinutes = minutes;
    if (_includeSleep) _updateToken(_token.text);
  }

  @override
  void dispose() {
    _token.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ProductionApp(
      journeyHeader: HealthConnectSleepCard(
        onActualSleepMinutesChanged: widget.client.sleepEndpoint == null
            ? null
            : _updateSleepMinutes,
      ),
      characterPortrait: buildBundledCharacterPortrait,
      onlineAdvice: (
        generate: _generateOnline,
        settings: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('招待トークンを入力すると、生成時に気分とキャラクターを送信します。'),
            if (!widget.initiallyShowToken)
              TextButton(
                onPressed: () => setState(() => _showToken = !_showToken),
                child: Text(_showToken ? '招待トークン欄を閉じる' : '招待トークンを入力'),
              ),
            if (_showToken)
              TextField(
                controller: _token,
                decoration: InputDecoration(labelText: widget.tokenLabel),
                obscureText: true,
                autocorrect: false,
                enableSuggestions: false,
                enableIMEPersonalizedLearning: false,
                onChanged: _updateToken,
              ),
            if (widget.client.sleepEndpoint != null)
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('睡眠時間をアドバイスに使う'),
                subtitle: const Text('オンにすると、取得済みの実睡眠時間（分）をアドバイス生成先に送信します。'),
                value: _includeSleep,
                onChanged: (value) {
                  _includeSleep = value;
                  _updateToken(_token.text);
                },
              ),
          ],
        ),
      ),
    );
  }
}
