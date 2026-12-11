// Platform-aware notification service. Local notifications only: Firebase
// Cloud Messaging was removed with the external SDKs (owner's 2026-12-09).

import 'package:omi/services/notifications/notification_interface.dart';
import 'package:omi/services/notifications/notification_service_local.dart' as local;

/// Factory function to create the notification service
NotificationInterface _createPlatformNotificationService() {
  return local.createLocalNotificationService();
}

/// Singleton notification service instance
/// Automatically selects the correct platform-specific implementation
class NotificationService {
  static NotificationInterface? _instance;

  /// Get the singleton notification service instance
  static NotificationInterface get instance {
    _instance ??= _createPlatformNotificationService();
    return _instance!;
  }

  /// Clear the instance (useful for testing)
  static void reset() {
    _instance = null;
  }
}
