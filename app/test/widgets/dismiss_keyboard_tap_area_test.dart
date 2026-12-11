import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:omi/widgets/dismiss_keyboard_tap_area.dart';

/// Pumps a [MaterialApp] whose own `builder` installs [DismissKeyboardTapArea]
/// exactly the way `app/lib/main.dart` does, so these tests exercise the real
/// integration shape and not a hand-built duplicate.
Future<void> _pumpApp(WidgetTester tester, Widget home) {
  return tester.pumpWidget(MaterialApp(
    builder: (_, child) => DismissKeyboardTapArea(child: child!),
    home: home,
  ));
}

void main() {
  testWidgets('tapping a blank area unfocuses the input (plain page)', (tester) async {
    final focus = FocusNode();
    addTearDown(focus.dispose);
    await _pumpApp(
      tester,
      Scaffold(
        body: Column(
          children: [
            Expanded(
              child: ListView(children: const [SizedBox(height: 100, child: Text('row'))]),
            ),
            TextField(focusNode: focus),
          ],
        ),
      ),
    );
    await tester.tap(find.byType(TextField));
    await tester.pump();
    expect(focus.hasFocus, isTrue, reason: 'the input should be focused after tapping it');

    // (100, 300) is inside the ListView but below its only row -> a blank spot.
    await tester.tapAt(const Offset(100, 300));
    await tester.pump();
    expect(focus.hasFocus, isFalse, reason: 'a blank-area tap must dismiss the keyboard');
  });

  testWidgets('tapping the blank body of a search page unfocuses the field (D-B8b-1)', (tester) async {
    final focus = FocusNode();
    addTearDown(focus.dispose);
    await _pumpApp(
      tester,
      Scaffold(
        body: SafeArea(
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.all(8),
                child: TextField(focusNode: focus, decoration: const InputDecoration(hintText: 'Search')),
              ),
              Expanded(child: ListView(children: const [Text('results')])),
            ],
          ),
        ),
      ),
    );
    await tester.tap(find.byType(TextField));
    await tester.pump();
    expect(focus.hasFocus, isTrue, reason: 'the search field should be focused');

    await tester.tapAt(const Offset(400, 400)); // blank area below the field row
    await tester.pump();
    expect(focus.hasFocus, isFalse, reason: 'a blank-area tap on the search page must dismiss the keyboard');
  });

  testWidgets('tapping the input itself does not unfocus it', (tester) async {
    final focus = FocusNode();
    addTearDown(focus.dispose);
    await _pumpApp(tester, Scaffold(body: TextField(focusNode: focus)));
    await tester.tap(find.byType(TextField));
    await tester.pump();
    expect(focus.hasFocus, isTrue);
  });

  testWidgets('tapping a button still fires its action', (tester) async {
    var pressed = 0;
    await _pumpApp(
      tester,
      Scaffold(
        body: Center(
          child: ElevatedButton(key: const Key('b'), onPressed: () => pressed++, child: const Text('Go')),
        ),
      ),
    );
    await tester.tap(find.byKey(const Key('b')));
    await tester.pumpAndSettle();
    expect(pressed, 1, reason: 'an inner button must win the gesture over the dismiss scrim');
  });

  testWidgets('scrolling does not dismiss the keyboard', (tester) async {
    final focus = FocusNode();
    addTearDown(focus.dispose);
    await _pumpApp(
      tester,
      Scaffold(
        body: Column(
          children: [
            Expanded(
              child: ListView(children: [for (var i = 0; i < 40; i++) ListTile(title: Text('item $i'))]),
            ),
            TextField(focusNode: focus, key: const Key('input')),
          ],
        ),
      ),
    );
    await tester.tap(find.byKey(const Key('input')));
    await tester.pump();
    expect(focus.hasFocus, isTrue);

    await tester.drag(find.byType(ListView), const Offset(0, -400));
    await tester.pumpAndSettle();
    expect(focus.hasFocus, isTrue, reason: 'drag wins over tap, so scrolling must not dismiss the keyboard');
  });

  testWidgets('tapping outside a modal still dismisses it', (tester) async {
    await _pumpApp(
      tester,
      Scaffold(
        body: Builder(
          builder: (context) => Center(
            child: ElevatedButton(
              onPressed: () => showDialog<void>(
                context: context,
                builder: (dialogContext) => const AlertDialog(title: Text('Dialog')),
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsOneWidget, reason: 'dialog should be open');

    await tester.tapAt(const Offset(20, 20)); // the scrim, outside the dialog
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing, reason: 'tapping outside must close the dialog');
  });

  testWidgets('the M3 chat-page opaque detector still unfocuses under the global scrim', (tester) async {
    final focus = FocusNode();
    addTearDown(focus.dispose);
    await _pumpApp(
      tester,
      Scaffold(
        body: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => FocusManager.instance.primaryFocus?.unfocus(),
          child: Column(
            children: [
              const Spacer(),
              TextField(focusNode: focus, key: const Key('chat_input')),
            ],
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(const Key('chat_input')));
    await tester.pump();
    expect(focus.hasFocus, isTrue);

    await tester.tapAt(const Offset(400, 200)); // blank area in the chat body
    await tester.pump();
    expect(focus.hasFocus, isFalse, reason: 'the chat page blank tap must still unfocus');
  });
}
