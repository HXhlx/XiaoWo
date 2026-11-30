import 'dart:convert';

import 'package:flutter/foundation.dart';

/// The retained paywall designs. Free users always get [trial].
enum PaywallVariant {
  /// The shipped `PlansSheet`, exactly as before the experiment existed.
  control('control'),

  /// The native port of the soft paywall from PR #21412 ("Outline" design).
  outline('outline'),

  /// A web page rendered in a webview; the page itself is the variant (`url` in the payload).
  web('web'),

  /// Native free-trial paywall (timeline + feature carousel), shown once right after sign-up
  /// and consent when the payload asks for the onboarding placement.
  trial('trial');

  const PaywallVariant(this.wireName);

  final String wireName;

  static PaywallVariant? fromWire(String? value) {
    for (final variant in values) {
      if (variant.wireName == value) return variant;
    }
    return null;
  }
}

/// The arm plus its placement.
@immutable
class PaywallExperimentConfig {
  const PaywallExperimentConfig({required this.variant, this.webUrl, this.onboardingPaywall = false});

  static const control = PaywallExperimentConfig(variant: PaywallVariant.control);
  static const trial = PaywallExperimentConfig(variant: PaywallVariant.trial, onboardingPaywall: true);

  final PaywallVariant variant;

  /// Only for [PaywallVariant.web]: the https page to render.
  final Uri? webUrl;

  /// Whether this arm also shows its paywall once at the end of first-run onboarding (a placement
  /// the control arm does not have).
  final bool onboardingPaywall;

  bool get isControl => variant == PaywallVariant.control;

  @override
  bool operator ==(Object other) =>
      other is PaywallExperimentConfig &&
      other.variant == variant &&
      other.webUrl == webUrl &&
      other.onboardingPaywall == onboardingPaywall;

  @override
  int get hashCode => Object.hash(variant, webUrl, onboardingPaywall);

  @override
  String toString() => 'PaywallExperimentConfig(${variant.wireName}, url: $webUrl, onboarding: $onboardingPaywall)';
}

/// Which paywall a free reader gets: always [PaywallExperimentConfig.trial]. Readers the backend says
/// cannot get a trial see the shipped sheet instead ([PaywallRouter]).
abstract final class PaywallExperiment {
  /// Default web page retained for explicit test configurations.
  static const defaultWebUrl = 'https://omi-paywall.vercel.app/';

  /// Parses one flag read into a config. Anything unexpected collapses to control.
  static PaywallExperimentConfig parse({String? variant, Object? payload}) {
    final arm = PaywallVariant.fromWire(variant);
    if (arm == null || arm == PaywallVariant.control) return PaywallExperimentConfig.control;

    Object? value = payload;
    if (value is String) {
      try {
        value = jsonDecode(value);
      } on FormatException {
        value = null;
      }
    }
    final map = value is Map ? value : const <Object?, Object?>{};
    final onboardingPaywall = map['onboarding_paywall'] == true;

    switch (arm) {
      case PaywallVariant.outline:
      case PaywallVariant.trial:
        return PaywallExperimentConfig(variant: arm, onboardingPaywall: onboardingPaywall);
      case PaywallVariant.web:
        final raw = map['url'];
        final url = raw is String ? Uri.tryParse(raw.trim()) : null;
        if (url == null || url.scheme != 'https' || url.host.isEmpty) return PaywallExperimentConfig.control;
        return PaywallExperimentConfig(variant: arm, webUrl: url, onboardingPaywall: onboardingPaywall);
      case PaywallVariant.control:
        return PaywallExperimentConfig.control;
    }
  }

  /// The graduated arm to show.
  static PaywallExperimentConfig get current => PaywallExperimentConfig.trial;
}
