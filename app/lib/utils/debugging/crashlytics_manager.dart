import 'dart:async';

import 'package:omi/env/physical_qualification.dart';
import 'package:flutter/material.dart';

import 'package:omi/utils/build_provenance.dart';
import 'package:omi/utils/debug_log_manager.dart';
import 'package:omi/utils/debugging/non_fatal_reporter.dart';
import 'package:omi/utils/logger.dart';

/// Local crash/error sink. Firebase Crashlytics was removed with the external
/// SDKs (owner's 2026-12-09 decision): crashes and non-fatals are recorded in
/// the on-device debug log and Talker instead of a remote plane, so the
/// existing local telemetry and triage surfaces keep working. The public API is
/// deliberately unchanged so the dozens of `crashReporter.*` call sites do not
/// change.
class CrashlyticsManager {
  static final CrashlyticsManager _instance = CrashlyticsManager._internal();
  static CrashlyticsManager get instance => _instance;

  CrashlyticsManager._internal();

  factory CrashlyticsManager() {
    return _instance;
  }

  static Future<void> init() async {
    if (PhysicalQualification.enabled) return;
    // Attach build provenance to the local error log (git SHA / build number).
    await applyBuildProvenanceKeys();
  }

  /// Log git SHA / build number once so a recorded error resolves to a commit.
  static Future<void> applyBuildProvenanceKeys() async {
    if (PhysicalQualification.enabled) return;
    final keys = BuildProvenance.fromEnvironment().asProperties;
    for (final entry in keys.entries) {
      DebugLogManager.logEvent('build_provenance', {entry.key: entry.value});
    }
  }

  void identifyUser(String email, String name, String userId) {
    DebugLogManager.logEvent('crash_identity', {
      'uid': userId,
      if (email.isNotEmpty) 'email': email,
      if (name.isNotEmpty) 'name': name,
    });
  }

  void logInfo(String message) {
    if (PhysicalQualification.enabled) return;
    Logger.debug(message);
  }

  void logError(String message) {
    if (PhysicalQualification.enabled) return;
    Logger.error('ERROR: $message');
  }

  void logWarn(String message) {
    if (PhysicalQualification.enabled) return;
    Logger.debug('WARN: $message');
  }

  void logDebug(String message) {
    if (PhysicalQualification.enabled) return;
    Logger.debug('DEBUG: $message');
  }

  void logVerbose(String message) {
    if (PhysicalQualification.enabled) return;
    Logger.debug('VERBOSE: $message');
  }

  void setUserAttribute(String key, String value) {
    if (PhysicalQualification.enabled) return;
    DebugLogManager.logEvent('crash_attribute', {key: value});
  }

  void setEnabled(bool isEnabled) {
    // No remote collection to toggle; the local log is already gated by
    // DebugLogManager's own setting.
  }

  Future<void> reportCrash(
    Object exception,
    StackTrace stackTrace, {
    Map<String, String>? userAttributes,
  }) async {
    if (PhysicalQualification.enabled) return;
    DebugLogManager.logError(exception, stackTrace, 'Crash');
  }

  Future<void> reportNonFatal(
    Object exception,
    StackTrace stackTrace, {
    Map<String, String> userAttributes = const {},
  }) async {
    if (PhysicalQualification.enabled) return;
    await recordNonFatalFailure(
      exception,
      stackTrace,
      record: (error, stack, {required fatal}) => DebugLogManager.logError(error, stack, 'NonFatal'),
      setAttribute: (key, value) => DebugLogManager.logEvent('crash_attribute', {key: value}),
      attributes: userAttributes,
    );
  }

  NavigatorObserver? getNavigatorObserver() {
    return null;
  }

  bool get isSupported => true;
}
