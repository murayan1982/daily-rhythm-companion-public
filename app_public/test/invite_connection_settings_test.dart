import 'dart:async';
import 'dart:convert';

import 'package:drc_production/components/production_daily_advice.dart';
import 'package:drc_public_app/invite_advice.dart';
import 'package:drc_public_app/invite_connection_settings.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets(
    'HTTPS settings save only the server and clear a token on change',
    (tester) async {
      const storage = MethodChannel('drc/invite_connection');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      String? savedOrigin;
      messenger.setMockMethodCallHandler(storage, (call) async {
        if (call.method == 'readOrigin') return savedOrigin;
        expect(call.method, 'writeOrigin');
        savedOrigin = call.arguments as String;
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(storage, null));

      final endpoints = <Uri>[];
      final pending = Completer<InviteAdviceHttpResponse>();
      var requests = 0;
      Widget app() => InviteConnectionApp(
        createClient: (endpoint) {
          endpoints.add(endpoint);
          return InviteAdviceClient(
            endpoint: endpoint,
            transport: (_, _, _) {
              requests++;
              return pending.future;
            },
          );
        },
      );

      await tester.pumpWidget(app());
      await tester.pumpAndSettle();
      expect(find.text('招待トークン'), findsNothing);
      final settings = find.byTooltip('HTTPS 接続設定');
      final url = find.widgetWithText(TextField, 'Backend の HTTPS URL');
      final token = find.widgetWithText(TextField, '招待トークン');
      final save = find.widgetWithText(FilledButton, '保存');

      await tester.tap(settings);
      await tester.pumpAndSettle();
      await tester.enterText(url, 'http://first.example');
      await tester.pump();
      expect(tester.widget<FilledButton>(save).onPressed, isNull);
      await tester.enterText(url, 'https://first.example/');
      await tester.pump();
      await tester.enterText(token, 'private-token');
      await tester.ensureVisible(save);
      await tester.tap(save);
      await tester.pumpAndSettle();
      expect(savedOrigin, 'https://first.example');
      expect(endpoints.last, Uri.parse('https://first.example/v1/advice'));
      expect(token, findsNothing);

      for (final label in ['☀️ 元気', 'ミナ', 'アドバイス生成']) {
        final target = find.text(label);
        await tester.ensureVisible(target);
        await tester.tap(target);
        await tester.pumpAndSettle();
      }
      expect(requests, 1);
      expect(find.text('AIアドバイスを生成しています。'), findsOneWidget);

      await tester.tap(settings);
      await tester.pumpAndSettle();
      await tester.enterText(url, 'https://second.example');
      await tester.pump();
      expect(tester.widget<TextField>(token).controller!.text, isEmpty);
      await tester.ensureVisible(save);
      await tester.tap(save);
      await tester.pumpAndSettle();
      expect(savedOrigin, 'https://second.example');
      expect(
        endpoints.every((endpoint) => endpoint.host == 'first.example'),
        isTrue,
      );
      pending.complete((status: 401, body: ''));
      await tester.pumpAndSettle();
      expect(find.text(ProductionDailyAdvice.fallbackNotice), findsNothing);
      expect(find.text('HTTPS 接続設定で、接続先が発行した招待トークンを確認してください。'), findsNothing);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpWidget(app());
      await tester.pumpAndSettle();
      await tester.tap(settings);
      await tester.pumpAndSettle();
      expect(
        tester.widget<TextField>(url).controller!.text,
        'https://second.example',
      );
      expect(tester.widget<TextField>(token).controller!.text, isEmpty);
    },
  );

  testWidgets('sleep advice needs a checked server and an explicit opt-in', (
    tester,
  ) async {
    const storage = MethodChannel('drc/invite_connection');
    const sleep = MethodChannel('drc/health_connect_sleep');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    String? savedOrigin;
    messenger.setMockMethodCallHandler(storage, (call) async {
      if (call.method == 'readOrigin') return savedOrigin;
      expect(call.method, 'writeOrigin');
      savedOrigin = call.arguments as String;
      return null;
    });
    Map<String, Object?> sleepRecord = {'status': 'denied'};
    messenger.setMockMethodCallHandler(sleep, (call) async {
      expect(call.method, 'read');
      expect(call.arguments, {'includeActualSleep': true});
      return sleepRecord;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(storage, null);
      messenger.setMockMethodCallHandler(sleep, null);
    });

    final requests = <Map<String, dynamic>>[];
    final healthChecks = <Uri>[];
    Widget app() => InviteConnectionApp(
      checkHealth: (url) async {
        healthChecks.add(url);
        return (
          status: 200,
          sleepAdvice: url.host == 'new.example' ? '1' : null,
        );
      },
      createClient: (endpoint) => InviteAdviceClient(
        endpoint: endpoint.replace(path: '/v1/conversation/advice'),
        betaControls: (_, _, _, _) => const Text('会話・音声コントロール'),
        transport: (target, headers, body) async {
          expect(target.path, '/v1/conversation/advice');
          expect(headers['X-DRC-Advice-Expression'], '1');
          requests.add(jsonDecode(body) as Map<String, dynamic>);
          return (
            status: 200,
            body:
                '{"message":"アドバイス","advice_ref":"'
                'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","voice_available":true,'
                '"expression_tag":"supportive"}',
          );
        },
      ),
    );

    Future<void> tap(Finder target) async {
      await tester.ensureVisible(target);
      await tester.tap(target);
      await tester.pumpAndSettle();
    }

    Future<void> configure(String host, {bool check = true}) async {
      await tap(find.byTooltip('HTTPS 接続設定'));
      await tester.enterText(
        find.widgetWithText(TextField, 'Backend の HTTPS URL'),
        'https://$host',
      );
      await tester.pumpAndSettle();
      if (check) await tap(find.text('接続確認'));
      await tester.enterText(
        find.widgetWithText(TextField, '招待トークン'),
        'test-invite',
      );
      await tap(find.text('保存'));
    }

    Future<void> select() async {
      await tap(find.text('☀️ 元気'));
      await tap(find.text('ミナ'));
    }

    final toggle = find.widgetWithText(SwitchListTile, '睡眠時間をアドバイスに使う');
    SwitchListTile toggleState() => tester.widget<SwitchListTile>(toggle);
    final generate = find.text('アドバイス生成');
    final read = find.text('睡眠を読み込む');
    const normal = {'mood': 'energetic', 'character_id': 'gentle_mina'};
    const record = {
      'status': 'ok',
      'start': 0,
      'end': 25200000,
      'minutes': 420,
      'actualSleepMinutes': 367,
    };

    await tester.pumpWidget(app());
    await tester.pumpAndSettle();
    await configure('new.example', check: false);
    expect(toggle, findsNothing);
    await configure('new.example');
    expect(healthChecks, [Uri.parse('https://new.example/health')]);
    expect(toggleState().value, isFalse);
    expect(toggleState().onChanged, isNull);

    await select();
    await tap(read);
    expect(toggleState().onChanged, isNull);
    await tap(generate);
    expect(requests.last, normal);

    sleepRecord = record;
    await tap(read);
    expect(toggleState().onChanged, isNotNull);
    expect(toggleState().value, isFalse);
    await tap(generate);
    expect(requests.last, normal);
    await tap(toggle);
    await tap(generate);
    expect(requests.last, {...normal, 'total_sleep_minutes': 367});
    expect(find.text('😌'), findsOneWidget);
    expect(find.text('会話・音声コントロール'), findsOneWidget);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(toggleState().value, isFalse);
    expect(toggleState().onChanged, isNull);
    await tap(generate);
    expect(requests.last, normal);

    sleepRecord = {'status': 'empty'};
    await tap(read);
    expect(toggleState().onChanged, isNull);
    await tap(generate);
    expect(requests.last, normal);

    sleepRecord = record;
    await tap(read);
    await tap(toggle);
    await configure('old.example');
    expect(healthChecks.last, Uri.parse('https://old.example/health'));
    expect(toggle, findsNothing);
    await select();
    await tap(read);
    await tap(generate);
    expect(requests.last, normal);

    await configure('new.example');
    expect(toggleState().value, isFalse);
    expect(toggleState().onChanged, isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();
    await configure('new.example', check: false);
    expect(toggle, findsNothing);
  });
}
