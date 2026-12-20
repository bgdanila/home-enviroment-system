import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';

import 'models.dart';

/// Phone notifications (banner, lock screen) for readings that leave
/// the optimal range. Works while the app is open or recently in the
/// background; iOS pauses the connection soon after the app is closed.
class Notifier {
  static final _plugin = FlutterLocalNotificationsPlugin();
  static bool _ready = false;
  static int _id = 0;

  static Future<void> init() async {
    if (kIsWeb) return;
    const darwin = DarwinInitializationSettings(
      requestAlertPermission: true,
      requestSoundPermission: true,
      requestBadgePermission: false,
    );
    try {
      await _plugin.initialize(
        settings: const InitializationSettings(
          android: AndroidInitializationSettings('@mipmap/ic_launcher'),
          iOS: darwin,
          macOS: darwin,
        ),
      );
      await _plugin
          .resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>()
          ?.requestNotificationsPermission();
      _ready = true;
    } catch (e) {
      debugPrint('notifications unavailable: $e');
    }
  }

  static Future<void> show(Level level, String title, String body) async {
    if (!_ready) return;
    final details = NotificationDetails(
      android: AndroidNotificationDetails(
        'readings',
        'Sensor alerts',
        channelDescription: 'A reading left the optimal range',
        importance: level == Level.bad ? Importance.high : Importance.defaultImportance,
        priority: level == Level.bad ? Priority.high : Priority.defaultPriority,
      ),
      iOS: const DarwinNotificationDetails(presentAlert: true, presentBanner: true, presentSound: true),
      macOS: const DarwinNotificationDetails(presentAlert: true, presentBanner: true, presentSound: true),
    );
    await _plugin.show(id: _id++, title: title, body: body, notificationDetails: details);
  }
}
