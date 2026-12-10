/// App-local location value types. They replace the `geolocator` package's `Position` and
/// `LocationPermission`, so the foreground location code no longer depends on geolocator (whose
/// Android build pulled in Google Play services location). The shape mirrors what the capture code
/// and its tests use; nothing here talks to a platform.
enum LocationPermission { denied, deniedForever, whileInUse, always }

/// One location fix. [timestamp] is when the platform says the fix was taken (UTC).
class Position {
  const Position({
    required this.latitude,
    required this.longitude,
    required this.timestamp,
    this.altitude,
    this.accuracy,
  });

  final double latitude;
  final double longitude;
  final double? altitude;
  final double? accuracy;
  final DateTime timestamp;
}
