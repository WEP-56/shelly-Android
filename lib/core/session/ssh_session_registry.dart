import 'dart:async';
import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:uuid/uuid.dart';

import '../../app/models.dart';
import '../../features/history/history_repository.dart';
import '../background/background_service_channel.dart';
import '../diagnostics/app_log.dart';
import '../ssh/ssh_connection_factory.dart';
import '../ssh/ssh_models.dart';
import '../ssh/ssh_session_controller.dart';
import '../terminal/terminal_session_adapter.dart';
import '../tmux/tmux_launcher.dart';

/// One live SSH session, owned by [SshSessionRegistry] rather than by a page.
///
/// The controller and the terminal buffer outlive the terminal screen, which is
/// what lets the user leave a device running, open another one, and come back to
/// unbroken scrollback.
class SshSessionEntry {
  SshSessionEntry({
    required this.host,
    required this.session,
    required this.terminal,
    required this.startedAt,
    required this.historySessionId,
  });

  final HostProfile host;
  final SshSessionController session;
  final TerminalSessionAdapter terminal;
  final DateTime startedAt;

  /// Groups this session's commands in the history list; stable for the whole
  /// life of the entry, reconnects included.
  final String historySessionId;

  /// True while a terminal page for this session is on screen.
  bool hasUi = false;

  /// The tmux session this shell attached to, re-attached after a reconnect.
  String? tmuxSession;

  /// Cleared once the remote turns out to have no tmux, so a reconnect does not
  /// probe for it again.
  bool tmuxAvailable = true;

  SshConnectionState _lastState = SshConnectionState.idle;

  String get id => host.id;

  Map<String, Object?> toNotificationJson() => {
    'id': id,
    'title': host.name,
    'subtitle': '${host.username}@${host.host}:${host.port}',
    'startTimeMs': startedAt.millisecondsSinceEpoch,
    'status': session.state.label,
  };
}

/// Process-wide table of running SSH sessions.
///
/// Sessions start from the device list and live until the user stops them or the
/// process ends, so several devices can stay connected at once and leaving the
/// terminal page no longer kills the shell. Every change is mirrored to the
/// Android foreground service, which is what keeps the sockets scheduled while
/// the app sits in the background.
class SshSessionRegistry extends ChangeNotifier with WidgetsBindingObserver {
  SshSessionRegistry({
    required SshConnectionFactory connections,
    required HistoryRepository history,
    required HostTrustPrompt promptForHostTrust,
    required TmuxLauncher tmux,
    required AppSettings settings,
    BackgroundServiceChannel background = const BackgroundServiceChannel(),
  }) : _connections = connections,
       _history = history,
       _promptForHostTrust = promptForHostTrust,
       _tmux = tmux,
       _settings = settings,
       _background = background {
    _background.registerHandler(onDisconnectSession: stop, onStopAll: stopAll);
    WidgetsBinding.instance.addObserver(this);
    // Self-heal on startup: a previous process may have died with the service
    // running, and this first (empty) sync removes any notification it left.
    unawaited(_sync());
  }

  static const _logTag = 'sessions';

  final SshConnectionFactory _connections;
  final HistoryRepository _history;
  final HostTrustPrompt _promptForHostTrust;
  final TmuxLauncher _tmux;
  final BackgroundServiceChannel _background;

  final Map<String, SshSessionEntry> _entries = {};
  final Map<String, VoidCallback> _listeners = {};

  AppSettings _settings;
  bool _syncing = false;
  bool _syncQueued = false;
  String? _lastPayload;
  bool _notificationPermissionMissing = false;

  /// Insertion ordered, so the device list and the notification agree.
  List<SshSessionEntry> get entries => List.unmodifiable(_entries.values);

  SshSessionEntry? operator [](String hostId) => _entries[hostId];

  bool contains(String hostId) => _entries.containsKey(hostId);

  /// True when 后台保持连接 is on but Android will not let us post the ongoing
  /// notification, so background keep-alive is *not* in effect.
  bool get notificationPermissionMissing => _notificationPermissionMissing;

  /// Starts a session for [host], or returns the running one.
  SshSessionEntry start(HostProfile host) {
    final existing = _entries[host.id];
    if (existing != null) return existing;
    final session = SshSessionController(
      host: host,
      factory: _connections,
      promptForHostTrust: _promptForHostTrust,
      keepAlive: _settings.keepAlive,
      autoReconnect: _settings.autoReconnect,
    );
    final entry = SshSessionEntry(
      host: host,
      session: session,
      terminal: TerminalSessionAdapter(session: session),
      startedAt: DateTime.now(),
      historySessionId: const Uuid().v4(),
    );
    // Recording lives here rather than on the page, so history keeps working
    // while the session runs with no UI.
    entry.terminal.onCommandSubmitted = (command) =>
        unawaited(_recordCommand(entry, command));
    _entries[host.id] = entry;
    void listener() => _onSessionChanged(entry);
    _listeners[host.id] = listener;
    session.addListener(listener);
    AppLog.instance.info(_logTag, 'session started for ${host.id}');
    notifyListeners();
    unawaited(session.connect());
    unawaited(_sync());
    return entry;
  }

  /// Disconnects and forgets one session. Also the handler for the
  /// notification's per-session 断开 action.
  Future<void> stop(String hostId) async {
    final entry = _entries.remove(hostId);
    if (entry == null) return;
    final listener = _listeners.remove(hostId);
    if (listener != null) entry.session.removeListener(listener);
    // Listeners first: an open terminal page leaves as soon as its entry is
    // gone, before the controller it is reading from is disposed.
    notifyListeners();
    await entry.session.disconnect();
    entry.terminal.dispose();
    entry.session.dispose();
    AppLog.instance.info(_logTag, 'session stopped for $hostId');
    await _sync();
  }

  Future<void> stopAll() async {
    for (final hostId in _entries.keys.toList()) {
      await stop(hostId);
    }
  }

  /// Called when the settings change: new sessions pick up keepAlive and
  /// autoReconnect, and the background switch decides whether the service runs.
  void applySettings(AppSettings settings) {
    _settings = settings;
    unawaited(_sync());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      // Timers stall while the app is backgrounded, so the heartbeat may have
      // missed the moment a link died. The terminal page probes its own session;
      // every other one is probed here, so the device list does not keep showing
      // 已连接 for a socket the server dropped an hour ago.
      for (final entry in _entries.values) {
        if (!entry.hasUi) unawaited(entry.session.checkHealth());
      }
      return;
    }
    if (state != AppLifecycleState.paused) return;
    if (_settings.backgroundService) return;
    // With 后台保持连接 off there is no foreground service to keep this process
    // scheduled, so the sessions are closed deliberately instead of being frozen
    // into shells that look connected and eat every keystroke.
    AppLog.instance.info(_logTag, 'app paused, closing sessions');
    unawaited(stopAll());
  }

  void _onSessionChanged(SshSessionEntry entry) {
    final state = entry.session.state;
    final previous = entry._lastState;
    entry._lastState = state;
    notifyListeners();
    unawaited(_sync());
    if (state == SshConnectionState.connected &&
        previous != SshConnectionState.connected) {
      unawaited(_attachTmux(entry));
    }
  }

  Future<void> _attachTmux(SshSessionEntry entry) async {
    if (!_settings.tmuxAuto || !entry.tmuxAvailable) return;
    try {
      final outcome = await _tmux.attach(
        entry.session,
        host: entry.host,
        remembered: entry.tmuxSession,
        showSelector: _settings.tmuxShowSelector,
        defaultName: _settings.tmuxSessionName,
      );
      entry.tmuxSession = outcome.sessionName;
      entry.tmuxAvailable = outcome.available;
    } on Object catch (error) {
      AppLog.instance.warning(_logTag, 'tmux attach failed', error: error);
      entry.session.emitNotice('接入 tmux 失败，继续使用普通 shell。');
    }
  }

  Future<void> _recordCommand(SshSessionEntry entry, String command) async {
    try {
      await _history.record(
        hostId: entry.host.id,
        sessionId: entry.historySessionId,
        command: command,
      );
    } on HistoryRepositoryException catch (error) {
      AppLog.instance.warning(
        _logTag,
        'recording command history failed',
        error: error,
      );
    }
  }

  /// Serialized so overlapping state changes cannot interleave two payloads and
  /// leave the notification describing an older set of sessions.
  Future<void> _sync() async {
    if (_syncing) {
      _syncQueued = true;
      return;
    }
    _syncing = true;
    try {
      do {
        _syncQueued = false;
        await _syncOnce();
      } while (_syncQueued);
    } finally {
      _syncing = false;
    }
  }

  Future<void> _syncOnce() async {
    if (!_settings.backgroundService || _entries.isEmpty) {
      // Unconditional: stopping a service that is not running is a no-op, and
      // it clears a notification left behind by an earlier process.
      await _background.stopService();
      _lastPayload = null;
      _notificationPermissionMissing = false;
      return;
    }
    if (!await _background.hasNotificationPermission() &&
        !await _background.requestNotificationPermission()) {
      // Android will not run a foreground service without its notification, so
      // there is nothing to fall back to: say so instead of implying the
      // sessions survive backgrounding.
      if (!_notificationPermissionMissing) {
        _notificationPermissionMissing = true;
        AppLog.instance.warning(
          _logTag,
          'notification permission denied, background keep-alive unavailable',
        );
        notifyListeners();
      }
      return;
    }
    if (_notificationPermissionMissing) {
      _notificationPermissionMissing = false;
      notifyListeners();
    }
    if (!await _background.isServiceRunning()) {
      await _background.startService();
      _lastPayload = null;
    }
    final payload = jsonEncode({
      'sessions': [
        for (final entry in _entries.values) entry.toNotificationJson(),
      ],
    });
    if (payload == _lastPayload) return;
    _lastPayload = payload;
    await _background.updateSessions(payload);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    for (final entry in _entries.values) {
      final listener = _listeners[entry.id];
      if (listener != null) entry.session.removeListener(listener);
      entry.terminal.dispose();
      entry.session.dispose();
    }
    _entries.clear();
    _listeners.clear();
    unawaited(_background.stopService());
    super.dispose();
  }
}
