import '../core/security/app_lock_settings.dart';
import '../core/terminal/terminal_input.dart';

enum ThemePreference { light, dark, system }

enum HostAuthType { password, privateKey }

class HostProfile {
  const HostProfile({
    required this.id,
    required this.name,
    required this.host,
    required this.port,
    required this.username,
    required this.authType,
    required this.credentialRef,
    required this.createdAt,
    required this.updatedAt,
    this.lastPath,
  });

  final String id;
  final String name;
  final String host;
  final int port;
  final String username;
  final HostAuthType authType;
  final String? credentialRef;
  final String? lastPath;
  final DateTime createdAt;
  final DateTime updatedAt;

  String get user => username;

  HostProfile copyWith({
    String? name,
    String? host,
    int? port,
    String? username,
    HostAuthType? authType,
    String? credentialRef,
    String? lastPath,
    DateTime? updatedAt,
  }) {
    return HostProfile(
      id: id,
      name: name ?? this.name,
      host: host ?? this.host,
      port: port ?? this.port,
      username: username ?? this.username,
      authType: authType ?? this.authType,
      credentialRef: credentialRef ?? this.credentialRef,
      lastPath: lastPath ?? this.lastPath,
      createdAt: createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }
}

class HostDraft {
  const HostDraft({
    required this.name,
    required this.host,
    required this.port,
    required this.username,
    required this.authType,
    this.secret,
  });

  final String name;
  final String host;
  final int port;
  final String username;
  final HostAuthType authType;
  final String? secret;
}

class HostSaveRequest {
  const HostSaveRequest({required this.draft, this.existing});

  final HostDraft draft;
  final HostProfile? existing;
}

class AppSettings {
  const AppSettings({
    this.fontSize = 12.5,
    this.cursorBlink = true,
    this.keepAlive = true,
    this.autoReconnect = true,
    this.compression = true,
    this.sound = false,
    this.lock = const AppLockSettings(),
    this.haptics = true,
    this.terminalWakeLock = true,
    this.globalWakeLock = false,
    this.backgroundService = false,
    this.tmuxAuto = false,
    this.tmuxShowSelector = true,
    this.tmuxSessionName = 'shelly',
    this.extraKeys = defaultTerminalExtraKeys,
  });

  final double fontSize;
  final bool cursorBlink;
  final bool keepAlive;
  final bool autoReconnect;
  final bool compression;
  final bool sound;

  /// Which surfaces ask for system authentication, and the re-lock delay.
  final AppLockSettings lock;
  final bool haptics;

  /// Keeps the screen awake while a terminal page is open. With the screen off,
  /// Dart timers stall, the heartbeat stops, and the server drops the session.
  final bool terminalWakeLock;

  /// Keeps the screen awake everywhere in the app.
  final bool globalWakeLock;

  /// Runs the Android foreground service so backgrounded sessions stay
  /// connected. Off by default: it costs an ongoing notification.
  final bool backgroundService;

  /// Attaches every new shell to tmux, so work survives a dropped link.
  final bool tmuxAuto;

  /// Asks which tmux session to attach to when the remote already has some.
  final bool tmuxShowSelector;

  /// The session name used when creating one, and when the selector is off.
  final String tmuxSessionName;
  final List<TerminalExtraKey> extraKeys;

  AppSettings copyWith({
    double? fontSize,
    bool? cursorBlink,
    bool? keepAlive,
    bool? autoReconnect,
    bool? compression,
    bool? sound,
    AppLockSettings? lock,
    bool? haptics,
    bool? terminalWakeLock,
    bool? globalWakeLock,
    bool? backgroundService,
    bool? tmuxAuto,
    bool? tmuxShowSelector,
    String? tmuxSessionName,
    List<TerminalExtraKey>? extraKeys,
  }) {
    return AppSettings(
      fontSize: fontSize ?? this.fontSize,
      cursorBlink: cursorBlink ?? this.cursorBlink,
      keepAlive: keepAlive ?? this.keepAlive,
      autoReconnect: autoReconnect ?? this.autoReconnect,
      compression: compression ?? this.compression,
      sound: sound ?? this.sound,
      lock: lock ?? this.lock,
      haptics: haptics ?? this.haptics,
      terminalWakeLock: terminalWakeLock ?? this.terminalWakeLock,
      globalWakeLock: globalWakeLock ?? this.globalWakeLock,
      backgroundService: backgroundService ?? this.backgroundService,
      tmuxAuto: tmuxAuto ?? this.tmuxAuto,
      tmuxShowSelector: tmuxShowSelector ?? this.tmuxShowSelector,
      tmuxSessionName: tmuxSessionName ?? this.tmuxSessionName,
      extraKeys: extraKeys ?? this.extraKeys,
    );
  }

  Map<String, Object> toJson() => {
    'fontSize': fontSize,
    'cursorBlink': cursorBlink,
    'keepAlive': keepAlive,
    'autoReconnect': autoReconnect,
    'compression': compression,
    'sound': sound,
    // Flat keys, including the original `biometric` flag.
    ...lock.toJson(),
    'haptics': haptics,
    'terminalWakeLock': terminalWakeLock,
    'globalWakeLock': globalWakeLock,
    'backgroundService': backgroundService,
    'tmuxAuto': tmuxAuto,
    'tmuxShowSelector': tmuxShowSelector,
    'tmuxSessionName': tmuxSessionName,
    'extraKeys': [for (final key in extraKeys) key.id],
  };

  factory AppSettings.fromJson(Map<String, Object?> json) {
    return AppSettings(
      fontSize: (json['fontSize'] as num?)?.toDouble() ?? 12.5,
      cursorBlink: json['cursorBlink'] as bool? ?? true,
      keepAlive: json['keepAlive'] as bool? ?? true,
      autoReconnect: json['autoReconnect'] as bool? ?? true,
      compression: json['compression'] as bool? ?? true,
      sound: json['sound'] as bool? ?? false,
      lock: AppLockSettings.fromJson(json),
      haptics: json['haptics'] as bool? ?? true,
      terminalWakeLock: json['terminalWakeLock'] as bool? ?? true,
      globalWakeLock: json['globalWakeLock'] as bool? ?? false,
      backgroundService: json['backgroundService'] as bool? ?? false,
      tmuxAuto: json['tmuxAuto'] as bool? ?? false,
      tmuxShowSelector: json['tmuxShowSelector'] as bool? ?? true,
      tmuxSessionName: json['tmuxSessionName'] as String? ?? 'shelly',
      extraKeys: parseTerminalExtraKeyOrder(json['extraKeys']),
    );
  }
}
