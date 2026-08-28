/// Shell commands used to discover and attach tmux sessions.
///
/// Pure string building, so every command that Shelly can send to a remote shell
/// on the user's behalf is reviewable in one place.
abstract final class TmuxCommands {
  /// Single quotes for POSIX shells: inside them the quote itself is the only
  /// character that needs escaping.
  static String quote(String value) => "'${value.replaceAll("'", r"'\''")}'";

  /// Prints the tmux path, or nothing (and a non-zero status) when it is absent.
  static const findTmux = 'command -v tmux';

  static const listSessions =
      "tmux list-sessions -F "
      "'#{session_name}|#{session_windows}|#{?session_attached,1,0}'";

  /// Attaches [name] when it exists and creates it otherwise, so the first
  /// connect and a reconnect can use the same command. tmux restores the
  /// session's active window itself, so nothing else has to be remembered.
  static String attachOrCreate(String name) =>
      'tmux new-session -A -s ${quote(name)}';
}

/// One line of [TmuxCommands.listSessions] output.
class TmuxSessionInfo {
  const TmuxSessionInfo({
    required this.name,
    required this.windows,
    required this.attached,
  });

  final String name;
  final int windows;
  final bool attached;

  /// Parses `name|windows|attached`; returns null for anything else, which is
  /// how shell noise (a banner line, an error) is dropped instead of becoming a
  /// bogus session entry.
  static TmuxSessionInfo? tryParse(String line) {
    final parts = line.trim().split('|');
    if (parts.length != 3 || parts.first.isEmpty) return null;
    final windows = int.tryParse(parts[1]);
    if (windows == null) return null;
    return TmuxSessionInfo(
      name: parts.first,
      windows: windows,
      attached: parts[2] == '1',
    );
  }
}
