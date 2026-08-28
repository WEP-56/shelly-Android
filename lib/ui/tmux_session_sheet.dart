import 'package:flutter/material.dart';

import '../app/app_theme.dart';
import '../app/models.dart';
import '../core/tmux/tmux_commands.dart';
import 'settings_tiles.dart';

/// Asks which tmux session a freshly connected shell should attach to.
///
/// Returns the session name, or null to stay on a plain shell — which is also
/// what dismissing the sheet means.
Future<String?> showTmuxSessionSheet(
  BuildContext context, {
  required HostProfile host,
  required List<TmuxSessionInfo> sessions,
  required String defaultName,
}) {
  final colors = context.shelly;
  return showModalBottomSheet<String>(
    context: context,
    showDragHandle: true,
    builder: (context) => SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SheetHeader(
              icon: Icons.dashboard_customize_outlined,
              title: '接入 tmux 会话',
              subtitle: host.name,
            ),
            const SizedBox(height: 8),
            for (final session in sessions)
              ListTile(
                leading: Icon(
                  session.attached
                      ? Icons.desktop_windows_outlined
                      : Icons.desktop_access_disabled_outlined,
                  color: colors.onSurface2,
                ),
                title: Text(session.name),
                subtitle: Text(
                  '${session.windows} 个窗口'
                  '${session.attached ? ' · 已有客户端接入' : ''}',
                ),
                onTap: () => Navigator.pop(context, session.name),
              ),
            const Divider(height: 8),
            ListTile(
              leading: Icon(Icons.add_rounded, color: colors.onSurface2),
              title: const Text('新建会话'),
              subtitle: Text(defaultName),
              onTap: () => Navigator.pop(context, defaultName),
            ),
            ListTile(
              leading: Icon(Icons.terminal_rounded, color: colors.onSurface2),
              title: const Text('使用普通 shell'),
              subtitle: const Text('本次连接不接入 tmux'),
              onTap: () => Navigator.pop(context),
            ),
          ],
        ),
      ),
    ),
  );
}
