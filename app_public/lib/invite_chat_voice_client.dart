import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'debug_advice_conversation.dart';
import 'debug_advice_playback.dart';
import 'invite_advice.dart';

typedef InviteAudioTransport =
    Future<Uint8List> Function(
      Uri url,
      Map<String, String> headers,
      String body,
    );

class InviteChatVoiceClient {
  InviteChatVoiceClient({
    required this.endpoint,
    required this.token,
    InviteAdviceTransport? transport,
    InviteAudioTransport? audioTransport,
  }) : _transport = transport ?? InviteAdviceClient.post,
       _audioTransport = audioTransport ?? _fetchAudio;

  final Uri endpoint;
  final String token;
  final InviteAdviceTransport _transport;
  final InviteAudioTransport _audioTransport;
  final _audio = <(String?, String), Future<Uint8List>>{};
  static final _refPattern = RegExp(r'^[A-Za-z0-9_-]{32}$');

  Map<String, String> get _headers => {
    HttpHeaders.authorizationHeader: 'Bearer $token',
    HttpHeaders.contentTypeHeader: 'application/json; charset=utf-8',
  };

  Future<Map<String, dynamic>> _json(
    String path,
    Map<String, Object> data,
  ) async {
    final result = await _transport(
      endpoint.replace(path: '/v1/conversation/$path'),
      _headers,
      jsonEncode(data),
    );
    if (result.status == 404 && (path == 'start' || path == 'turn')) {
      throw const InviteConversationUnavailable();
    }
    if (result.status != 200) {
      throw const HttpException('Conversation request failed');
    }
    final json = jsonDecode(result.body);
    if (json is! Map<String, dynamic>) {
      throw const FormatException('Invalid conversation response');
    }
    return json;
  }

  Future<DebugChatSession> start(String adviceRef) async {
    final json = await _json('start', {'advice_ref': adviceRef});
    final id = json['session_id'];
    final limit = json['turn_limit'];
    if (id is! String ||
        !_refPattern.hasMatch(id) ||
        limit is! int ||
        limit < 1) {
      throw const FormatException('Invalid conversation session');
    }
    return (id: id, turnLimit: limit);
  }

  Future<DebugChatReply> send(
    String sessionId,
    int turn,
    String message,
  ) async {
    final json = await _json('turn', {
      'session_id': sessionId,
      'turn': turn,
      'message': message,
    });
    final reply = json['message'];
    final ref = json['voice_ref'];
    if (json.length != 2 ||
        !json.containsKey('voice_ref') ||
        reply is! String ||
        reply.trim().isEmpty ||
        reply.trim().runes.length > 240 ||
        (ref != null && (ref is! String || !_refPattern.hasMatch(ref)))) {
      throw const FormatException('Invalid conversation reply');
    }
    return (
      message: reply.trim(),
      expressionTag: 'idle',
      voiceRef: ref as String?,
    );
  }

  Future<void> end(String sessionId) async {
    _audio.removeWhere((key, _) => key.$1 == sessionId);
    await _json('end', {'session_id': sessionId});
  }

  Future<Uint8List> adviceAudio(String ref) =>
      _cachedAudio((null, ref), '/v1/advice/voice', {'advice_ref': ref});

  Future<Uint8List> replyAudio(String sessionId, String ref) =>
      _cachedAudio((sessionId, ref), '/v1/conversation/voice', {
        'session_id': sessionId,
        'voice_ref': ref,
      });

  Future<Uint8List> _cachedAudio(
    (String?, String) key,
    String path,
    Map<String, String> body,
  ) async {
    final pending = _audio.putIfAbsent(
      key,
      () => _audioTransport(
        endpoint.replace(path: path),
        _headers,
        jsonEncode(body),
      ),
    );
    try {
      return await pending;
    } catch (_) {
      if (identical(_audio[key], pending)) _audio.remove(key);
      rethrow;
    }
  }

  static Future<Uint8List> _fetchAudio(
    Uri url,
    Map<String, String> headers,
    String body,
  ) async {
    final client = HttpClient()..findProxy = (_) => 'DIRECT';
    try {
      return await (() async {
        final request = await client.postUrl(url);
        request.followRedirects = false;
        request.persistentConnection = false;
        headers.forEach(request.headers.set);
        request.headers.set(HttpHeaders.acceptHeader, 'audio/mpeg');
        request.add(utf8.encode(body));
        final response = await request.close();
        if (response.statusCode == HttpStatus.tooManyRequests) {
          throw const AdviceAudioQuotaExceeded();
        }
        return readAdviceAudio(response);
      })().timeout(const Duration(seconds: 15));
    } finally {
      client.close(force: true);
    }
  }
}
