import 'dart:async';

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
}
