import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nox_iptv/widgets/guide_status_pill.dart';

void main() {
  Widget wrap(String? label) =>
      MaterialApp(home: Scaffold(body: GuideStatusPill(label: label)));

  testWidgets('nothing is drawn while no refresh is running', (tester) async {
    await tester.pumpWidget(wrap(null));
    expect(find.byKey(const ValueKey('guide-status-pill')), findsNothing);
  });

  testWidgets('a running refresh is named over the guide', (tester) async {
    await tester.pumpWidget(wrap('Updating TV guide…'));
    expect(find.text('Updating TV guide…'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
  });
}
