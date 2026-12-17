import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'package:omi/pages/onboarding/find_device/page.dart';
import 'package:omi/pages/onboarding/variants/pocket/accessory_pairing_step.dart';
import 'package:omi/pages/onboarding/variants/pocket/pocket_wake_step.dart';

import 'package:omi/providers/device_provider.dart';
import 'package:omi/providers/onboarding_provider.dart';
import 'package:omi/services/devices/accessory_setup.dart';
import 'package:omi/ui/ui.dart';
import 'package:omi/utils/l10n_extensions.dart';
import 'package:omi/utils/platform/platform_manager.dart';
import 'package:omi/widgets/connection_guide_sheet.dart';

/// Pairing with no "do you have an 小蜗" question: one page that says how to
/// wake the device and then finds and connects it.
///
/// The scan, the permission block, the pairing-failure retry and the
/// connection guide all live on that one page; there is no separate page
/// before it. On iOS 18+ with AccessorySetupKit, Apple's accessory sheet is
/// the only way the app may find a new device, so that sheet takes the place
/// of the list. "Not now" leaves the step; back leaves it too.
class PocketPairingStep extends StatefulWidget {
  const PocketPairingStep({super.key, required this.onDone});

  /// `true` when a 小蜗 was connected, `false` when the reader left without one.
  final void Function(bool connected) onDone;

  @override
  State<PocketPairingStep> createState() => _PocketPairingStepState();
}

class _PocketPairingStepState extends State<PocketPairingStep> {
  bool _done = false;

  /// iOS 18+ with AccessorySetupKit; resolved once (the sheet opens when it is).
  bool? _accessorySetup = AccessorySetup.instance.isActiveSync;

  bool _advanceScheduled = false;

  @override
  void initState() {
    super.initState();
    if (_accessorySetup == null) {
      unawaited(AccessorySetup.instance.isActive().then((active) {
        if (mounted) setState(() => _accessorySetup = active);
      }));
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _maybeAdvanceOnReconnect();
    });
  }

  /// The pendant already connected, or a saved one reconnecting on its own while the step is open,
  /// completes pairing once. A tap-to-connect still connecting or settling is left to
  /// [OnboardingProvider.handleTap], which calls goNext itself after its settle and persistence. A
  /// tap that finished after the reader left (Not now) advances here when they come back.
  void _maybeAdvanceOnReconnect() {
    if (_done || _advanceScheduled) return;
    final devices = context.read<DeviceProvider>();
    final onboarding = context.read<OnboardingProvider>();
    if (!devices.isConnected || devices.connectedDevice == null) return;
    if (onboarding.isClicked || onboarding.connectingToDeviceId != null || onboarding.isSettlingConnection) return;
    _advanceScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _advanceScheduled = false;
      if (!mounted || _done) return;
      // Re-check after the frame: the pendant may have dropped, or a tap may have started.
      final d = context.read<DeviceProvider>();
      final o = context.read<OnboardingProvider>();
      if (d.isConnected &&
          d.connectedDevice != null &&
          !o.isClicked &&
          o.connectingToDeviceId == null &&
          !o.isSettlingConnection) {
        _finish(true);
      }
    });
  }

  @override
  void dispose() {
    _done = true;
    super.dispose();
  }

  void _finish(bool connected) {
    // A connect that settles after the reader left (Back, Not now) must not advance twice.
    if (_done || !mounted) return;
    _done = true;
    PlatformManager.instance.analytics
        .track('Onboarding Device Choice', properties: {'choice': connected ? 'connected' : 'skipped'});
    widget.onDone(connected);
  }

  /// Back (button, system back or the iOS swipe) leaves as skipped; mid-connect it never claims a
  /// connection.
  void _back() {
    final devices = context.read<DeviceProvider>();
    final onboarding = context.read<OnboardingProvider>();
    _finish(devices.isConnected &&
        devices.connectedDevice != null &&
        !onboarding.isClicked &&
        onboarding.connectingToDeviceId == null &&
        !onboarding.isSettlingConnection);
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _back();
      },
      // Rebuilds on connection and tap-settle changes, so a delayed reconnect, or a tap that settled
      // after the reader left and came back, still advances.
      child: Consumer2<DeviceProvider, OnboardingProvider>(
        builder: (context, devices, onboarding, _) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) _maybeAdvanceOnReconnect();
          });
          return _page();
        },
      ),
    );
  }

  Widget _page() {
    // iOS 18+: Apple's accessory sheet is the only way the app may find a new device there.
    if (_accessorySetup == true) {
      return AccessoryPairingStep(
        onConnected: () => _finish(true),
        onSkip: () => _finish(false),
      );
    }
    return _scanPage();
  }

  /// The one find-device-and-connect page: how to wake the device, then the
  /// nearby list with the tap-to-connect path. Scanning, the permission
  /// block, the pairing-failure retry and "Not now" are part of the list.
  Widget _scanPage() {
    return Scaffold(
      backgroundColor: OmiColors.surface0,
      body: ListView(
        children: [
          const SizedBox(height: OmiSpacing.lg),
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: OmiSpacing.xl),
            child: PocketWakeInstructions(),
          ),
          const SizedBox(height: OmiSpacing.md),
          FindDevicesPage(
            isFromOnboarding: true,
            goNext: () => _finish(true),
            includeSkip: true,
            onSkip: () => _finish(false),
          ),
        ],
      ),
      bottomNavigationBar: Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.of(context).padding.bottom + OmiSpacing.md, top: OmiSpacing.sm),
        child: OmiButton.tertiary(
          key: const Key('pairing_connection_guide_button'),
          label: context.l10n.connectionGuide,
          icon: Icons.info_outline,
          size: OmiButtonSize.compact,
          onPressed: () => ConnectionGuideSheet.show(context),
        ),
      ),
    );
  }
}
