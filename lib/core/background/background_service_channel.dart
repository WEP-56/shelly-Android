import 'package:flutter/services.dart';

/// Flutter half of the Android foreground-service contract.
///
/// Flutter → native: [isServiceRunning], [hasNotificationPermission],
/// [requestNotificationPermission], [startService], [stopService],
/// [updateSessions]. Native → Flutter: `disconnectSession{id}` and
/// `stopAllConnections`, delivered through [registerHandler] from the
/// notification's actions.
class BackgroundServiceChannel {
  const BackgroundServiceChannel();

  static const _channel = MethodChannel('com.wep56.shelly_android/background');

  Future<bool> isServiceRunning() async =>
      await _channel.invokeMethod<bool>('isServiceRunning') ?? false;

  /// Whether an ongoing notification can be posted at all: on API 33+ this also
  /// covers the POST_NOTIFICATIONS runtime grant.
  Future<bool> hasNotificationPermission() async =>
      await _channel.invokeMethod<bool>('hasNotificationPermission') ?? false;

  /// Shows the system permission prompt and resolves to the answer. Below
  /// API 33 there is nothing to ask for, so a blocked channel resolves `false`.
  Future<bool> requestNotificationPermission() async =>
      await _channel.invokeMethod<bool>('requestNotificationPermission') ??
      false;

  Future<void> startService() => _channel.invokeMethod<void>('startService');

  Future<void> stopService() => _channel.invokeMethod<void>('stopService');

  /// [payload] is `{"sessions":[{id,title,subtitle,startTimeMs,status}]}`; it
  /// reaches the lock screen, so it carries no commands, paths or secrets.
  Future<void> updateSessions(String payload) =>
      _channel.invokeMethod<void>('updateSessions', payload);

  void registerHandler({
    required Future<void> Function(String id) onDisconnectSession,
    required Future<void> Function() onStopAll,
  }) {
    _channel.setMethodCallHandler((call) async {
      switch (call.method) {
        case 'disconnectSession':
          final arguments = call.arguments as Map<Object?, Object?>;
          await onDisconnectSession(arguments['id'] as String);
        case 'stopAllConnections':
          await onStopAll();
      }
    });
  }
}
