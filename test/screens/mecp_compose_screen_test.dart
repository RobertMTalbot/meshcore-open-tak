import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:meshcore_open/connector/meshcore_connector.dart';
import 'package:meshcore_open/l10n/app_localizations.dart';
import 'package:meshcore_open/mecp/mecp_codebook.dart';
import 'package:meshcore_open/screens/mecp_compose_screen.dart';
import 'package:meshcore_open/team/team_service.dart';
import 'package:meshcore_open/theme/mesh_theme.dart';
import 'package:meshcore_open/widgets/chat_send_pipeline.dart';
import 'package:provider/provider.dart';

class _Connector extends MeshCoreConnector {
  bool connected = true;

  @override
  bool get isConnected => connected;
}

void main() {
  late _Connector connector;
  late List<String> sent;

  Future<void> open(
    WidgetTester tester, {
    int maxBytes = 140,
    Future<TeamFix?> Function()? phoneFix,
  }) async {
    tester.view.physicalSize = const Size(800, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    connector = _Connector();
    sent = [];
    await tester.runAsync(() => MecpCodebook.load('en'));
    await tester.pumpWidget(
      ChangeNotifierProvider<MeshCoreConnector>.value(
        value: connector,
        child: MaterialApp(
          theme: MeshTheme.dark(),
          localizationsDelegates: const [
            AppLocalizations.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          supportedLocales: AppLocalizations.supportedLocales,
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => MecpComposeScreen(
                    recipient: 'Public',
                    maxBytes: maxBytes,
                    callsign: 'W0ABC',
                    fix: () => TeamFix(
                      lat: 39.7392,
                      lon: -104.9903,
                      time: DateTime(2026),
                      source: TeamFixSource.radio,
                    ),
                    phoneFix: phoneFix ?? () async => null,
                    guard: ChatSendGuard(),
                    send: (line) async => sent.add(line),
                  ),
                ),
              ),
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
  }

  Finder field(String label) => find.widgetWithText(TextField, label);

  Future<void> pick(WidgetTester tester, String severity, String code) async {
    await tester.tap(find.widgetWithText(ChoiceChip, severity));
    await tester.enterText(field('Search codes'), code);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(ValueKey('mecp-code-$code')));
    await tester.pumpAndSettle();
  }

  Finder sendButton() => find.ancestor(
    of: find.text('Send'),
    matching: find.bySubtype<FilledButton>(),
  );

  bool canSend(WidgetTester tester) =>
      tester.widget<FilledButton>(sendButton()).onPressed != null;

  testWidgets('sends what was picked', (tester) async {
    await open(tester);
    expect(canSend(tester), isFalse);
    await pick(tester, 'ROUTINE', 'L04');
    await tester.enterText(field('Number of people'), '4');
    await tester.pumpAndSettle();
    await tester.tap(sendButton());
    await tester.pumpAndSettle();
    expect(sent, ['MECP/3/L04 ~W0ABC 4pax']);
    expect(find.byType(MecpComposeScreen), findsNothing);
  });

  testWidgets('a MAYDAY asks first; a drill does not', (tester) async {
    await open(tester);
    await pick(tester, 'MAYDAY', 'M01');
    await tester.tap(sendButton());
    await tester.pumpAndSettle();
    expect(find.text('Send a real MAYDAY?'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(sent, isEmpty);

    await tester.tap(find.widgetWithText(SwitchListTile, 'This is a drill'));
    await tester.tap(
      find.widgetWithText(SwitchListTile, 'Include my position'),
    );
    await tester.pumpAndSettle();
    await tester.tap(sendButton());
    await tester.pumpAndSettle();
    expect(sent, ['MECP/0/D01 M01 39.7392,-104.9903 ~W0ABC']);
  });

  testWidgets('a MAYDAY marked only as a test (D02) still asks', (
    tester,
  ) async {
    await open(tester);
    await pick(tester, 'MAYDAY', 'D02');
    await tester.tap(sendButton());
    await tester.pumpAndSettle();
    expect(find.text('Send a real MAYDAY?'), findsOneWidget);
    expect(sent, isEmpty);
  });

  testWidgets('too long: cannot be sent', (tester) async {
    await open(tester, maxBytes: 40);
    await pick(tester, 'SAFETY', 'T01');
    await tester.enterText(field('Note'), 'x' * 22);
    await tester.pumpAndSettle();
    await pick(tester, 'SAFETY', 'T02');
    expect(canSend(tester), isFalse);
  });

  testWidgets('disconnected: the form stays', (tester) async {
    await open(tester);
    await pick(tester, 'SAFETY', 'T01');
    connector.connected = false;
    await tester.tap(sendButton());
    await tester.pumpAndSettle();
    expect(sent, isEmpty);
    expect(find.byType(MecpComposeScreen), findsOneWidget);
  });

  final positionSwitch = find.widgetWithText(
    SwitchListTile,
    'Include my position',
  );

  testWidgets('position: the phone comes before the radio, and Send waits', (
    tester,
  ) async {
    final gps = Completer<TeamFix?>();
    await open(tester, phoneFix: () => gps.future);
    await pick(tester, 'SAFETY', 'T01');
    await tester.tap(positionSwitch);
    await tester.pumpAndSettle();
    expect(canSend(tester), isFalse);
    gps.complete(
      TeamFix(
        lat: 40.5,
        lon: -105.25,
        accuracy: 8,
        time: DateTime(2026),
        source: TeamFixSource.phone,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('(GPS)'), findsOneWidget);
    await tester.tap(sendButton());
    await tester.pumpAndSettle();
    expect(sent, ['MECP/2/T01 40.5,-105.25 ~W0ABC']);
  });

  testWidgets('position: a late fix does not switch it back on', (
    tester,
  ) async {
    final gps = Completer<TeamFix?>();
    await open(tester, phoneFix: () => gps.future);
    await pick(tester, 'SAFETY', 'T01');
    await tester.tap(positionSwitch);
    await tester.pumpAndSettle();
    await tester.tap(positionSwitch);
    await tester.pumpAndSettle();
    expect(canSend(tester), isTrue);
    gps.complete(
      TeamFix(
        lat: 40.5,
        lon: -105.25,
        time: DateTime(2026),
        source: TeamFixSource.phone,
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(sendButton());
    await tester.pumpAndSettle();
    expect(sent, ['MECP/2/T01 ~W0ABC']);
  });

  testWidgets('position: without phone GPS a MAYDAY says it is the radio one', (
    tester,
  ) async {
    await open(tester);
    await pick(tester, 'MAYDAY', 'M01');
    await tester.tap(positionSwitch);
    await tester.pumpAndSettle();
    expect(find.textContaining('No phone GPS.'), findsOneWidget);
    await tester.tap(sendButton());
    await tester.pumpAndSettle();
    expect(find.textContaining('the one set on the radio'), findsOneWidget);
    expect(sent, isEmpty);
  });
}
