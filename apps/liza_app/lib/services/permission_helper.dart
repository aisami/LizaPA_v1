import 'dart:io';

import 'package:permission_handler/permission_handler.dart';

class PermissionHelper {
  Future<void> requestMicrophone() async {
    if (Platform.isAndroid || Platform.isIOS) {
      await Permission.microphone.request();
    }
  }

  Future<void> requestSpeech() async {
    // iOS only; Android uses mic permission and on-device recognition.
    if (Platform.isIOS) {
      final status = await Permission.speech.status;
      if (!status.isGranted) {
        await Permission.speech.request();
      }
    }
  }

  Future<void> requestNotifications() async {
    if (Platform.isAndroid || Platform.isIOS) {
      await Permission.notification.request();
    }
  }
}

// Helper for late import from UI without coupling
Future<PermissionHelper> importPermissionHelper() async => PermissionHelper();
