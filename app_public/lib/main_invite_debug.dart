import 'package:drc_production/production_app.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'debug_advice_playback.dart';
import 'debug_advice_conversation.dart';
import 'debug_ai_advice.dart';
import 'health_connect_sleep_card.dart';
import 'invite_advice.dart';
import 'invite_conversation_controls.dart';

void main() {
  runApp(
    kDebugMode
        ? buildInviteDebugApp(
            enableVoice: const bool.fromEnvironment('DRC_DEBUG_INVITE_VOICE'),
            enableConversation: const bool.fromEnvironment(
              'DRC_DEBUG_INVITE_CHAT',
            ),
          )
        : const ProductionApp(journeyHeader: HealthConnectSleepCard()),
  );
}

final _loopbackEndpoint = Uri.http('127.0.0.1:8000', '/v1/advice');
final _debugAdviceEndpoint = _loopbackEndpoint.replace(
  path: '/debug/invite/advice',
);

Widget buildInviteDebugApp({
  required bool enableVoice,
  bool enableConversation = false,
  InviteAdviceTransport? transport,
  DebugAdviceTransport? conversationTransport,
  DebugCharacterVoice? characterVoice,
}) {
  final endpoint = enableConversation
      ? _debugAdviceEndpoint.replace(path: '/debug/invite/conversation/advice')
      : enableVoice
      ? _debugAdviceEndpoint
      : _loopbackEndpoint;
  final debugClient = DebugAiAdviceClient(
    endpoint: endpoint,
    transport: conversationTransport,
  );
  return InviteAdviceApp(
    client: InviteAdviceClient(
      endpoint: endpoint,
      transport: transport,
      sleepEndpoint: _debugAdviceEndpoint,
      conversationControls: !enableConversation
          ? null
          : (character, reference, audio) => InviteConversationControls(
              key: UniqueKey(),
              conversation: (close, playback) => DebugAdviceConversation(
                character: character,
                inviteMode: true,
                playback: enableVoice ? playback : null,
                voice: enableVoice
                    ? (id) => adviceVoiceWithFetch(
                        (ref) => debugClient.fetchConversationAudio(id, ref),
                      )
                    : null,
                start: () => debugClient.startConversation(reference),
                send: debugClient.sendChatTurn,
                end: debugClient.endConversation,
                onClose: close,
              ),
              audio: audio,
            ),
      audioControls: !enableVoice
          ? null
          : (character, ref) => InvitePlayback(
              key: UniqueKey(),
              voice:
                  characterVoice?.call(character) ??
                  adviceVoiceFor(
                    (ref) => debugClient.requestGeneratedCharacterAudio(
                      character,
                      ref,
                    ),
                  ),
              reference: ref,
            ),
    ),
    tokenLabel: '招待トークン（検証用）',
    initiallyShowToken: true,
  );
}
