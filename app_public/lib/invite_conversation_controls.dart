import 'package:flutter/material.dart';

import 'debug_advice_playback.dart';

class InviteConversationControls extends StatefulWidget {
  const InviteConversationControls({
    required super.key,
    required this.conversation,
    required this.audio,
  });

  final Widget Function(VoidCallback close, DebugAdvicePlayback playback)
  conversation;
  final Widget? audio;

  @override
  State<InviteConversationControls> createState() =>
      _InviteConversationControlsState();
}

class _InviteConversationControlsState
    extends State<InviteConversationControls> {
  final _playback = DebugAdvicePlayback();
  bool _open = false;

  @override
  void dispose() {
    _playback.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_open) {
      return widget.conversation(() {
        _playback.stop();
        setState(() => _open = false);
      }, _playback);
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ?widget.audio,
        TextButton(
          onPressed: () => setState(() => _open = true),
          child: const Text('会話を続ける'),
        ),
      ],
    );
  }
}

class InvitePlayback extends StatefulWidget {
  const InvitePlayback({
    required super.key,
    required this.voice,
    required this.reference,
  });

  final DebugAdviceVoice voice;
  final String reference;

  @override
  State<InvitePlayback> createState() => InvitePlaybackState();
}

class InvitePlaybackState extends State<InvitePlayback> {
  final _playback = DebugAdvicePlayback();

  @override
  void dispose() {
    _playback.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => DebugAdvicePlaybackControls(
    playback: _playback,
    voice: widget.voice,
    input: widget.reference,
    playLabel: '音声再生',
    replacePlayWithStop: true,
  );
}
