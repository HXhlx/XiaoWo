// Pigeon contracts are build-time inputs; the package is a dev dependency.
// ignore: depend_on_referenced_packages
import 'package:pigeon/pigeon.dart';

// Dedicated contract for the foreground location module (Android LocationManager, iOS
// CLLocationManager). Kept separate from pigeon_interfaces.dart so the module owns its generated
// files end to end. This replaces the geolocator plugin, whose Android build dragged in
// play-services-location. No background location: every call runs while the app is visible, and
// permission comes from the app's existing permission_handler flow.
//
// Regenerate with: dart run pigeon --input lib/location_interface.dart
@ConfigurePigeon(
  PigeonOptions(
    dartOut: 'lib/gen/location_pigeon.g.dart',
    dartOptions: DartOptions(),
    swiftOut: 'ios/Runner/Location/LocationPigeon.g.swift',
    // PigeonCommunicator.g.swift already defines `PigeonError`; a second generated file with the
    // default error class name would collide.
    swiftOptions: SwiftOptions(errorClassName: 'LocationPigeonError'),
    kotlinOut: 'android/app/src/main/kotlin/com/friend/ios/location/LocationPigeon.g.kt',
    // PigeonCommunicator.g.kt (package com.friend.ios) already declares the default FlutterError;
    // an own package + error class keeps the two generated files disjoint.
    kotlinOptions: KotlinOptions(package: 'com.friend.ios.location', errorClassName: 'LocationPigeonError'),
    dartPackageName: 'omi_location',
  ),
)

/// One location fix. [timeMs] is the fix time in Unix epoch milliseconds (UTC). [altitude] and
/// [accuracy] are meters; either may be absent when the platform does not provide it.
class LocationFix {
  double latitude;
  double longitude;
  double? altitude;
  double? accuracy;
  int timeMs;
  LocationFix(this.latitude, this.longitude, this.altitude, this.accuracy, this.timeMs);
}

/// Dart -> native. Every call is foreground-only and never prompts for permission: permission is
/// granted through the app's existing permission_handler flow before capture runs.
@HostApi()
abstract class LocationHostApi {
  /// Whether the system location service (GPS/network provider) is enabled.
  bool isServiceEnabled();

  /// The most recent cached fix from any enabled provider, or null when none is cached.
  LocationFix? getLastKnown();

  /// A fresh fix, or null on timeout/unavailable. [timeoutMs] bounds the wait.
  @async
  LocationFix? getCurrent(int timeoutMs);
}
