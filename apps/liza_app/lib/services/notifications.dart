import 'package:flutter_local_notifications/flutter_local_notifications.dart';

class NotificationsService {
  final FlutterLocalNotificationsPlugin _plugin = FlutterLocalNotificationsPlugin();
  bool _inited = false;
  static const int _recordingNotificationId = 2001;

  Future<void> init() async {
    if (_inited) return;
    const android = AndroidInitializationSettings('@mipmap/ic_launcher');
    const ios = DarwinInitializationSettings();
    await _plugin.initialize(const InitializationSettings(android: android, iOS: ios));
    _inited = true;
  }

  Future<void> showReply(String title, String body) async {
    await init();
    const androidDetails = AndroidNotificationDetails(
      'liza_replies', 'Liza Replies',
      channelDescription: 'Assistant replies from Liza',
      importance: Importance.defaultImportance,
      priority: Priority.defaultPriority,
    );
    const iosDetails = DarwinNotificationDetails();
    const details = NotificationDetails(android: androidDetails, iOS: iosDetails);
    await _plugin.show(1001, title, body, details);
  }

  Future<void> showRecordingIndicator(String sessionId) async {
    await init();
    const androidDetails = AndroidNotificationDetails(
      'liza_recording',
      'Liza Recording',
      channelDescription: 'Active memory recording session indicator',
      importance: Importance.high,
      priority: Priority.high,
      ongoing: true,
      autoCancel: false,
      showWhen: true,
    );
    const iosDetails = DarwinNotificationDetails();
    const details = NotificationDetails(android: androidDetails, iOS: iosDetails);
    await _plugin.show(
      _recordingNotificationId,
      'Liza memory recording',
      'Session active: $sessionId',
      details,
    );
  }

  Future<void> clearRecordingIndicator() async {
    await init();
    await _plugin.cancel(_recordingNotificationId);
  }
}
