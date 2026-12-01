import 'package:drc_production/production_app.dart';
import 'package:flutter/material.dart';

import 'bundled_character_portrait.dart';
import 'debug_advice_conversation.dart';
import 'debug_advice_playback.dart';
import 'health_connect_sleep_card.dart';
import 'invite_advice.dart';
import 'invite_chat_voice_client.dart';
import 'invite_connection_settings.dart';
import 'invite_conversation_controls.dart';

void main() {
  runApp(
    InviteConnectionApp(
      defaultOrigin: _httpsAdviceEndpoint(
        const String.fromEnvironment('DRC_INVITE_ADVICE_URL'),
      )?.replace(path: ''),
      createClient: (endpoint) => _inviteClient(
        endpoint,
        enableChatVoice: const bool.fromEnvironment(
          'DRC_INVITE_CHAT_VOICE',
          defaultValue: true,
        ),
      ),
    ),
  );
}

Widget buildInviteReleaseApp({
  required String endpointUrl,
  bool enableChatVoice = false,
  InviteAdviceTransport? transport,
  InviteAudioTransport? audioTransport,
}) {
  final endpoint = _httpsAdviceEndpoint(endpointUrl);
  if (endpoint == null) {
    return const ProductionApp(
      journeyHeader: HealthConnectSleepCard(),
      characterPortrait: buildBundledCharacterPortrait,
    );
  }

  return InviteAdviceApp(
    client: _inviteClient(
      endpoint,
      enableChatVoice: enableChatVoice,
      transport: transport,
      audioTransport: audioTransport,
    ),
  );
}

InviteAdviceClient _inviteClient(
  Uri endpoint, {
  required bool enableChatVoice,
  InviteAdviceTransport? transport,
  InviteAudioTransport? audioTransport,
}) {
  return InviteAdviceClient(
    endpoint: enableChatVoice
        ? endpoint.replace(path: '/v1/conversation/advice')
        : endpoint,
    transport: transport,
    betaControls: !enableChatVoice
        ? null
        : (character, reference, voiceAvailable, token) {
            final client = InviteChatVoiceClient(
              endpoint: endpoint,
              token: token,
              transport: transport,
              audioTransport: audioTransport,
            );
            return InviteConversationControls(
              key: UniqueKey(),
              conversation: (close, playback) => DebugAdviceConversation(
                character: character,
                inviteMode: true,
                playback: playback,
                voice: (id) =>
                    adviceVoiceWithFetch((ref) => client.replyAudio(id, ref)),
                start: () => client.start(reference),
                send: client.send,
                end: client.end,
                onClose: close,
              ),
              audio: voiceAvailable
                  ? InvitePlayback(
                      key: UniqueKey(),
                      voice: adviceVoiceWithFetch(client.adviceAudio),
                      reference: reference,
                    )
                  : null,
            );
          },
  );
}

Uri? _httpsAdviceEndpoint(String value) {
  if (RegExp(r'[\s\\]').hasMatch(value)) return null;
  final endpoint = Uri.tryParse(value);
  if (endpoint == null ||
      endpoint.scheme != 'https' ||
      endpoint.host.isEmpty ||
      endpoint.authority.contains('@') ||
      endpoint.port < 1 ||
      endpoint.port > 65535 ||
      endpoint.path != '/v1/advice' ||
      endpoint.hasQuery ||
      endpoint.hasFragment) {
    return null;
  }
  return endpoint;
}
