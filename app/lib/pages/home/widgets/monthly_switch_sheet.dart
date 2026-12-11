import 'package:flutter/material.dart';

import 'package:omi/models/subscription.dart';

/// The declined-yearly-to-monthly switch is a purchase action: it charges a card through Stripe.
/// The in-app purchase flow is removed, so the surface stays a compiled no-op for its caller
/// (`PaymentIssueRow`), which still builds the "Switch to Monthly" affordance and reads `issue.monthlySwitch`.
///
/// The switch's POST. Kept so `PaymentIssueRow`'s injected `MonthlySwitchApplier?` field compiles;
/// it is never called.
typedef MonthlySwitchApplier = Future<Map<String, dynamic>?> Function({
  required String priceId,
  required int expectedAmount,
});

/// Opens the confirm sheet; the purchase is disabled, so it just reports no switch.
Future<bool> showMonthlySwitchSheet(BuildContext context,
    {required PaymentIssue issue, MonthlySwitchApplier? apply}) async {
  return false;
}

/// The sheet that used to confirm the switch. Kept only as a compiling placeholder; nothing opens it.
class MonthlySwitchSheet extends StatefulWidget {
  const MonthlySwitchSheet({super.key, required this.issue, this.apply, this.onSwitched});

  final PaymentIssue issue;
  final MonthlySwitchApplier? apply;
  final VoidCallback? onSwitched;

  @override
  State<MonthlySwitchSheet> createState() => _MonthlySwitchSheetState();
}

class _MonthlySwitchSheetState extends State<MonthlySwitchSheet> {
  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}
