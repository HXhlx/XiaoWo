import 'package:flutter/material.dart';

import 'package:omi/pages/conversations/home/home_model.dart';
import 'package:omi/pages/conversations/home/home_row_shell.dart';
import 'package:omi/ui/ui.dart';
import 'package:omi/utils/l10n_extensions.dart';

/// Everything a day holds over the plan's limit, as one row: locked conversations and held audio
/// together. A build that sells no plan says the recordings are kept, so the row is never a dead
/// end.
class HomeLockedRowView extends StatelessWidget {
  const HomeLockedRowView({super.key, required this.row});

  final HomeLockedRow row;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return HomeRowShell(
      key: Key('home_locked_${row.day.toIso8601String()}'),
      tile: HomeRowTile(child: Icon(Icons.lock_outline_rounded, size: 20, color: OmiColors.textSecondary)),
      title: l10n.homeLockedTitle(row.count),
      subtitle: l10n.homeLockedSubtitleNoPlans,
    );
  }
}
