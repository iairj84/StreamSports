import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nox_iptv/models/m3u_group.dart';
import 'package:nox_iptv/widgets/playlist_organisation_picker.dart';

M3uGroup group(String title) =>
    M3uGroup(title: title, playlistId: 'p', channels: const []);

Future<void> pump(WidgetTester tester, Widget child) =>
    tester.pumpWidget(MaterialApp(home: Scaffold(body: child)));

const button = 'Preview organised Live TV folders';
const title = 'Organised Live TV folders';

Future<void> openPreview(WidgetTester tester) async {
  await tester.tap(find.text(button));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('the preview shows the folders without choosing the layout',
      (tester) async {
    var chosen = 0;
    await pump(
        tester,
        PlaylistOrganisationPicker(
            value: 'provider',
            onChanged: (_) => chosen++,
            groups: () => [
                  group('UK| GENERAL ᴴᴰ/ᴿᴬᵂ'),
                  group('US| GENERAL HD'),
                  group('Unknown category'),
                ]));
    await openPreview(tester);
    expect(find.text(title), findsOneWidget);
    expect(find.textContaining('Movies and Series categories are not'),
        findsOneWidget);
    expect(find.text('UK guide'), findsOneWidget);
    expect(find.text('US guide'), findsOneWidget);
    expect(find.text('Unknown category'), findsOneWidget);
    expect(find.textContaining('nothing changes until you choose'),
        findsOneWidget);
    expect(chosen, 0, reason: 'A preview is not a choice');
  });

  testWidgets('a curated catalogue previews its curated folders',
      (tester) async {
    await pump(
        tester,
        PlaylistOrganisationPicker(
            value: 'provider',
            onChanged: (_) {},
            groups: () => [
                  group('TV Guide (UK)'),
                  group('TV Guide (US)'),
                  group('UK FORMULA 1 PPV'),
                ]));
    await openPreview(tester);
    expect(find.text('Formula 1'), findsOneWidget);
    expect(find.text('TV Guide (UK)'), findsOneWidget);
    // The tree collapses a folder holding one child, and the rail shows the
    // same thing; the preview must not invent a wrapper level.
    expect(find.text('Sports'), findsNothing);
  });

  testWidgets('playlist information rows are not part of the folders',
      (tester) async {
    await pump(
        tester,
        PlaylistOrganisationPicker(
            value: 'provider',
            onChanged: (_) {},
            groups: () => [
                  group('UK| GENERAL HD'),
                  group('⬇ Release update'),
                ]));
    await openPreview(tester);
    expect(find.textContaining('Release update'), findsNothing);
    expect(find.text('UK guide'), findsOneWidget);
  });

  testWidgets('an unloaded playlist explains there is nothing to preview',
      (tester) async {
    await pump(
        tester,
        PlaylistOrganisationPicker(
            value: 'provider', onChanged: (_) {}, groups: () => const []));
    await openPreview(tester);
    expect(find.textContaining('No categories are cached'), findsOneWidget);
  });

  testWidgets('the preview fits a phone-width surface', (tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await pump(
        tester,
        PlaylistOrganisationPicker(
            value: 'provider',
            onChanged: (_) {},
            groups: () => [
                  group('UK| GENERAL ᴴᴰ/ᴿᴬᵂ'),
                  group('UK| SPORTS HD'),
                  group('US| GENERAL HD'),
                ]));
    await openPreview(tester);
    expect(find.text('UK guide'), findsOneWidget);
    expect(tester.takeException(), isNull,
        reason: 'The dialog must wrap, not overflow, on a narrow surface');
  });

  testWidgets('a playlist that does not exist yet offers no preview',
      (tester) async {
    await pump(tester,
        PlaylistOrganisationPicker(value: 'provider', onChanged: (_) {}));
    expect(find.text(button), findsNothing);
  });

  testWidgets('a remote can open the preview and close it again',
      (tester) async {
    await pump(
        tester,
        PlaylistOrganisationPicker(
            value: 'provider',
            onChanged: (_) {},
            groups: () => [group('UK| GENERAL HD'), group('US| GENERAL HD')]));
    Focus.of(tester.element(find.text(button))).requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(find.text(title), findsOneWidget);
    Focus.of(tester.element(find.text('Close'))).requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(find.text(title), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a long catalogue is capped and says so', (tester) async {
    await pump(
        tester,
        PlaylistOrganisationPicker(
            value: 'provider',
            onChanged: (_) {},
            groups: () => [
                  for (var i = 1; i <= 500; i++) group('Provider category $i'),
                ]));
    await openPreview(tester);
    expect(find.textContaining('Showing the first 400 rows'), findsOneWidget);
    expect(find.text('Provider category 1'), findsOneWidget);
    expect(find.text('Provider category 500'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
