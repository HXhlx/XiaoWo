import 'package:flutter/material.dart';

/// Global "tap a blank area to dismiss the on-screen keyboard" handler for the
/// whole app, installed once as an ancestor in the `MaterialApp.builder`
/// (`app/lib/main.dart`).
///
/// Because it sits above the root Navigator it is in the hit-test path of every
/// route, so individual pages no longer need their own tap-to-unfocus handler.
/// It only reacts when nothing deeper handles the tap:
///
/// * [HitTestBehavior.translucent] (NOT `opaque`): the detector enters the hit
///   path over the whole surface but never claims the pointer, so every inner
///   target (buttons, list rows, switches, links, text fields, long-press
///   selection) still receives the tap and wins the gesture arena first.
/// * Its tap recognizer only fires when no descendant did: a blank spot, plain
///   text, padding or an empty list region. It then unfocuses the primary focus
///   (the on-screen keyboard goes away).
/// * A button/tappable wins the arena, so its own action runs and the keyboard
///   stays if it should (e.g. a "send" button).
/// * A drag wins the arena over the tap recognizer, so scrolling/panning never
///   dismisses the keyboard.
/// * Dialogs, bottom sheets and date pickers sit in their own route with a
///   `ModalBarrier` in front; tapping the scrim reaches that barrier first, so
///   "tap outside to close" is unchanged.
///
/// `excludeFromSemantics: true` keeps the extra node out of the accessibility
/// tree.
///
/// Kept as a named widget (not an inline GestureDetector) so the per-page
/// regression tests can pump it directly.
class DismissKeyboardTapArea extends StatelessWidget {
  const DismissKeyboardTapArea({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      excludeFromSemantics: true,
      behavior: HitTestBehavior.translucent,
      onTap: () => FocusManager.instance.primaryFocus?.unfocus(),
      child: child,
    );
  }
}
