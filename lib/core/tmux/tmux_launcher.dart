import 'dart:async';
import 'dart:convert';

import '../../app/models.dart';
import '../diagnostics/app_log.dart';
import '../ssh/ssh_session_controller.dart';
import 'tmux_commands.dart';

/// Asks the user which tmux session to attach to. Returns null to stay on a
/// plain shell.
typedef TmuxSessionPrompt =
    Future<String?> Function(
      HostProfile host,
      List<TmuxSessionInfo> sessions,
      String defaultName,
    );

class TmuxAttachOutcome {
  const TmuxAttachOutcome.attached(String this.sessionName) : available = true;

  /// The shell was left alone, either because the remote has no tmux
  /// ([available] false) or because the user chose a plain shell.
  const TmuxAttachOutcome.plainShell({required this.available})
    : sessionName = null;

  final String? sessionName;

  /// False only when the remote has no tmux binary, so the caller can stop
  /// probing for it on every reconnect.
  final bool available;
}

/// Attaches a freshly connected shell to tmux, so work survives a dropped link
/// or the app being killed: the terminal content is restored by the remote.
class TmuxLauncher {
  TmuxLauncher({required TmuxSessionPrompt prompt}) : _prompt = prompt;

  static const _logTag = 'tmux';

  /// tmux answers instantly when it exists; a longer wait here would only delay
  /// the shell the user is looking at.
  static const _commandTimeout = Duration(seconds: 5);

  final TmuxSessionPrompt _prompt;

  /// [remembered] is the session a previous attach settled on: after a reconnect
  /// it is re-attached directly, without asking again.
  Future<TmuxAttachOutcome> attach(
    SshSessionController session, {
    required HostProfile host,
    required String? remembered,
    required bool showSelector,
    required String defaultName,
  }) async {
    if (remembered != null) {
      session.sendText('${TmuxCommands.attachOrCreate(remembered)}\r');
      session.emitNotice('已重新接入 tmux 会话 $remembered。');
      return TmuxAttachOutcome.attached(remembered);
    }
    final tmuxPath = (await _capture(session, TmuxCommands.findTmux)).trim();
    if (tmuxPath.isEmpty) {
      AppLog.instance.info(_logTag, 'remote has no tmux binary');
      session.emitNotice('远端没有安装 tmux，已退回普通 shell。');
      return const TmuxAttachOutcome.plainShell(available: false);
    }
    var name = defaultName;
    if (showSelector) {
      final existing = await _listSessions(session);
      if (existing.isNotEmpty) {
        final chosen = await _prompt(host, existing, defaultName);
        if (chosen == null) {
          session.emitNotice('已跳过 tmux，使用普通 shell。');
          return const TmuxAttachOutcome.plainShell(available: true);
        }
        name = chosen;
      }
    }
    session.sendText('${TmuxCommands.attachOrCreate(name)}\r');
    return TmuxAttachOutcome.attached(name);
  }

  Future<List<TmuxSessionInfo>> _listSessions(
    SshSessionController session,
  ) async {
    final output = await _capture(session, TmuxCommands.listSessions);
    return output
        .split('\n')
        .map(TmuxSessionInfo.tryParse)
        .whereType<TmuxSessionInfo>()
        .toList();
  }

  /// Runs [command] on its own exec channel and returns stdout. stderr is
  /// ignored on purpose: `tmux list-sessions` writes "no server running" there
  /// and that is a normal answer, not a failure.
  Future<String> _capture(SshSessionController session, String command) async {
    final handle = await session.executeCommand(command);
    try {
      final chunks = await handle.stdout.toList().timeout(_commandTimeout);
      return utf8.decode(
        chunks.expand((chunk) => chunk).toList(),
        allowMalformed: true,
      );
    } finally {
      handle.close();
    }
  }
}
