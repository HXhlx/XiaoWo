import 'package:omi/utils/logger.dart';

/// The client refactor flags were retired at their legacy/off defaults.
abstract final class ClientRefactorFlags {
  static bool get serving => false;
  static Future<bool> chunkUploads() async => false;
  static Future<bool> custodyRelease() async => false;

  static void compare(String check, bool agrees) {
    if (!agrees)
      Logger.debug(
        'event=refactor_shadow lane=L5 check=$check outcome=disagree',
      );
  }
}
