import 'dart:async';

import 'package:drc_production/core/production_character.dart';
import 'package:flutter/material.dart';

import 'debug_advice_playback.dart';

typedef DebugChatSession = ({String id, int turnLimit});
typedef DebugChatReply = ({
  String message,
  String expressionTag,
  String? voiceRef,
});

class InviteConversationUnavailable implements Exception {
  const InviteConversationUnavailable();
}

class DebugAdviceConversation extends StatefulWidget {
  const DebugAdviceConversation({
    required this.character,
    this.adviceTag = 'idle',
    this.playback,
    required this.start,
    required this.send,
    required this.end,
    this.voice,
    this.inviteMode = false,
    required this.onClose,
    super.key,
  }) : assert((playback == null) == (voice == null));

  final ProductionCharacter character;
  final String adviceTag;
  final DebugAdvicePlayback? playback;
  final Future<DebugChatSession> Function() start;
  final Future<DebugChatReply> Function(
    String sessionId,
    int turn,
    String message,
  )
  send;
  final Future<void> Function(String sessionId) end;
  final DebugAdviceVoice Function(String sessionId)? voice;
  final bool inviteMode;
  final VoidCallback onClose;

  @override
  State<DebugAdviceConversation> createState() =>
      _DebugAdviceConversationState();
}

class _DebugAdviceConversationState extends State<DebugAdviceConversation> {
  final _input = TextEditingController();
  final _turns = <({String question, DebugChatReply reply})>[];
  DebugChatSession? _session;
  String? _pendingQuestion;
  String? _error;
  late bool _busy;
  bool _expired = false;

  @override
  void initState() {
    super.initState();
    _busy = !widget.inviteMode;
    if (_busy) unawaited(_start());
  }

  Future<DebugChatSession?> _openSession() async {
    final end = widget.end;
    final session = await widget.start();
    if (!mounted) {
      unawaited(_end(end, session.id));
      return null;
    }
    return session;
  }

  Future<void> _start() async {
    try {
      final session = await _openSession();
      if (session == null || !mounted) return;
      setState(() {
        _session = session;
        _busy = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = '会話を開始できませんでした。再試行するか、アドバイスを生成し直してください。';
      });
    }
  }

  Future<void> _send() async {
    final current = _session;
    final question = _input.text.trim();
    if ((current == null && !widget.inviteMode) ||
        _busy ||
        _expired ||
        (current != null && _turns.length >= current.turnLimit) ||
        question.isEmpty) {
      return;
    }
    widget.playback?.stop();
    setState(() {
      _pendingQuestion = question;
      _busy = true;
      _error = null;
    });
    try {
      final session = current ?? await _openSession();
      if (session == null || !mounted) return;
      if (current == null) setState(() => _session = session);
      final reply = await widget.send(session.id, _turns.length + 1, question);
      if (!mounted) return;
      setState(() {
        _turns.add((question: question, reply: reply));
        _pendingQuestion = null;
        _input.clear();
        _busy = false;
      });
    } on InviteConversationUnavailable {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _expired = true;
        _session = null;
        _error = '会話を続けられません。入力を残しました。アドバイスを生成し直してください。';
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = '返信を取得できませんでした。入力を残しました。再試行できます。';
      });
    }
  }

  static Future<void> _end(
    Future<void> Function(String) end,
    String session,
  ) async {
    try {
      await end(session);
    } catch (_) {
      // The Backend also expires idle conversations.
    }
  }

  @override
  void dispose() {
    if (_session case final session?) unawaited(_end(widget.end, session.id));
    _input.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final session = _session;
    final latest = _turns.lastOrNull?.reply;
    final full = session != null && _turns.length >= session.turnLimit;
    final name = productionCharacterOptionFor(widget.character).displayName;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        OutlinedButton(onPressed: widget.onClose, child: const Text('会話を終了')),
        if (widget.inviteMode) const Text('メッセージと直前のアドバイスを返信の生成に使います。'),
        if (!widget.inviteMode)
          DebugAdviceExpression(
            widget.character,
            latest?.expressionTag ?? widget.adviceTag,
          ),
        for (final turn in _turns) ...[
          Text('あなた：${turn.question}'),
          Semantics(
            liveRegion: true,
            child: Text('$name：${turn.reply.message}'),
          ),
        ],
        if (widget.playback != null &&
            session != null &&
            latest != null &&
            !_busy)
          if (latest.voiceRef case final ref?)
            DebugAdvicePlaybackControls(
              playback: widget.playback!,
              voice: widget.voice!(session.id),
              input: ref,
              playLabel: widget.inviteMode ? '音声再生' : '再生',
              replacePlayWithStop: widget.inviteMode,
            )
          else
            Text('$nameの読み上げは利用できません。'),
        if ((session != null || widget.inviteMode) && !full) ...[
          TextField(
            controller: _input,
            readOnly: _pendingQuestion != null,
            maxLength: 400,
            minLines: 1,
            maxLines: 3,
            decoration: InputDecoration(
              labelText: widget.inviteMode ? 'メッセージ' : '質問',
            ),
            onChanged: (_) => setState(() {}),
          ),
          TextButton(
            onPressed: !_busy && !_expired && _input.text.trim().isNotEmpty
                ? _send
                : null,
            child: Text(
              widget.inviteMode
                  ? '送信'
                  : _error == null
                  ? '質問を送る'
                  : '質問を再試行',
            ),
          ),
        ],
        if (full) const Text('この会話の上限に達しました。'),
        if (_busy)
          Semantics(
            liveRegion: true,
            child: Text(session == null ? '会話を開始しています。' : '返信を待っています。'),
          ),
        if (_error case final error?)
          Semantics(liveRegion: true, child: Text(error)),
        if (_error != null && session == null && !widget.inviteMode)
          TextButton(
            onPressed: () {
              setState(() {
                _busy = true;
                _error = null;
              });
              unawaited(_start());
            },
            child: const Text('会話の開始を再試行'),
          ),
      ],
    );
  }
}
