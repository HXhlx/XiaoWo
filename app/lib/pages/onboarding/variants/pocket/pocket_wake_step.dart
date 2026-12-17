import 'package:flutter/material.dart';

import 'package:omi/gen/assets.gen.dart';
import 'package:omi/ui/ui.dart';
import 'package:omi/utils/l10n_extensions.dart';

/// How to wake the device before it shows up in the nearby list: turn it on,
/// let it blink, and keep it close to the phone.
///
/// Text only. The onboarding carries no photos, so this is the whole
/// instruction; the pairing page shows it above the list it leads into.
class PocketWakeInstructions extends StatelessWidget {
  const PocketWakeInstructions({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Column(
      key: const Key('pairing_wake_instructions'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Semantics(header: true, child: Text(l10n.pairingTitleOmi, style: OmiType.title1)),
        const SizedBox(height: OmiSpacing.md),
        _WakeStep(textKey: const Key('pairing_wake_step_1'), number: 1, text: l10n.pairingWakeStepPress),
        _WakeStep(textKey: const Key('pairing_wake_step_2'), number: 2, text: l10n.pairingWakeStepLight),
        _WakeStep(textKey: const Key('pairing_wake_step_3'), number: 3, text: l10n.pairingWakeStepClose),
      ],
    );
  }
}

/// One numbered line of the wake instructions.
class _WakeStep extends StatelessWidget {
  const _WakeStep({super.key, required this.number, required this.text, this.textKey});

  final int number;
  final String text;

  /// Key on the instruction text itself, so a test can point at this line and
  /// not at the number beside it.
  final Key? textKey;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: OmiSpacing.sm),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 22,
            height: 22,
            alignment: Alignment.center,
            decoration: BoxDecoration(shape: BoxShape.circle, color: OmiColors.surface2),
            child: Text('$number', style: OmiType.caption.copyWith(fontWeight: FontWeight.w600)),
          ),
          const SizedBox(width: OmiSpacing.sm),
          Expanded(
            child: Text(
              text,
              key: textKey,
              style: OmiType.subhead.copyWith(color: OmiColors.textSecondary, height: 1.45),
            ),
          ),
        ],
      ),
    );
  }
}

/// The 小蜗 with a ring that tightens and releases: a press, on a loop. Shared by the pairing
/// screens so the device looks the same from "turn it on" to "connected". The light matches the
/// pendant's own: red while it is on and waiting for the phone, blue once connected.
class PressLoopIllustration extends StatelessWidget {
  const PressLoopIllustration({super.key, required this.animation, this.connected = false});

  final Animation<double> animation;

  /// Connected: blue light, and the ring settles into a steady green outline.
  final bool connected;

  @override
  Widget build(BuildContext context) {
    final pixelRatio = MediaQuery.devicePixelRatioOf(context);
    const imageSize = 112.0;
    return ExcludeSemantics(
      child: SizedBox(
        height: 196,
        width: double.infinity,
        child: AnimatedBuilder(
          animation: animation,
          builder: (context, child) {
            // 0–0.35 press in, 0.35–0.55 hold, 0.55–1 release and ripple out.
            final t = animation.value;
            final press = t < 0.35 ? t / 0.35 : (t < 0.55 ? 1.0 : 1 - ((t - 0.55) / 0.45));
            final ripple = t < 0.55 ? 0.0 : (t - 0.55) / 0.45;
            return Stack(
              alignment: Alignment.center,
              children: [
                if (!connected && ripple > 0)
                  Container(
                    width: imageSize + 90 * ripple,
                    height: imageSize + 90 * ripple,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      border: Border.all(color: OmiColors.textPrimary.withValues(alpha: 0.35 * (1 - ripple)), width: 2),
                    ),
                  ),
                if (connected)
                  Container(
                    width: imageSize + 24,
                    height: imageSize + 24,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      border: Border.all(color: OmiColors.success, width: 2.5),
                    ),
                  ),
                Transform.scale(scale: connected ? 1 : 1 - 0.05 * press, child: child),
              ],
            );
          },
          child: Image.asset(
            connected ? Assets.images.omiWithoutRope.path : Assets.images.omiWithoutRopeRed.path,
            width: imageSize,
            height: imageSize,
            cacheWidth: (imageSize * pixelRatio).round(),
            cacheHeight: (imageSize * pixelRatio).round(),
          ),
        ),
      ),
    );
  }
}
