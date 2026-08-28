import 'package:flutter/material.dart';

import '../app/app_theme.dart';
import '../core/ssh/ssh_models.dart';

/// Asks the user whether to trust a host key.
///
/// Lives outside the terminal page because sessions are owned by the session
/// registry now: a connection can be established, and drop and reconnect, with
/// no terminal on screen, so the prompt is shown through the root navigator
/// instead of a page's own context.
///
/// A changed fingerprint offers no way through: the only action closes the
/// dialog and refuses the connection.
Future<bool> promptForHostKeyTrust(
  BuildContext context,
  HostKeyChallenge challenge,
) async {
  return await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (context) => PopScope<void>(
          canPop: false,
          child: AlertDialog(
            title: Text(challenge.isChanged ? '主机密钥已变化' : '确认主机指纹'),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('${challenge.host}:${challenge.port}'),
                  const SizedBox(height: 14),
                  Text(
                    '算法',
                    style: TextStyle(
                      color: context.shelly.onSurface3,
                      fontSize: 11,
                    ),
                  ),
                  SelectableText(
                    challenge.algorithm,
                    style: const TextStyle(
                      fontFamily: 'monospace',
                      fontSize: 12,
                    ),
                  ),
                  const SizedBox(height: 12),
                  if (challenge.previousFingerprint != null) ...[
                    Text(
                      '已保存的 SHA256 指纹',
                      style: TextStyle(
                        color: context.shelly.onSurface3,
                        fontSize: 11,
                      ),
                    ),
                    SelectableText(
                      challenge.previousFingerprint!,
                      style: const TextStyle(
                        fontFamily: 'monospace',
                        fontSize: 11,
                      ),
                    ),
                    const SizedBox(height: 12),
                  ],
                  Text(
                    challenge.isChanged ? '服务器当前提供的 SHA256 指纹' : 'SHA256 指纹',
                    style: TextStyle(
                      color: context.shelly.onSurface3,
                      fontSize: 11,
                    ),
                  ),
                  SelectableText(
                    challenge.fingerprint,
                    style: const TextStyle(
                      fontFamily: 'monospace',
                      fontSize: 11,
                    ),
                  ),
                  const SizedBox(height: 14),
                  Text(
                    challenge.isChanged
                        ? '连接已阻止。请先通过可信渠道核对新指纹，再返回设置删除旧记录。'
                        : '请通过可信渠道核对指纹。接受后，该算法的指纹会保存到本机。',
                    style: TextStyle(
                      color: challenge.isChanged
                          ? Theme.of(context).colorScheme.error
                          : context.shelly.onSurface2,
                      fontSize: 11.5,
                      height: 1.5,
                    ),
                  ),
                ],
              ),
            ),
            actions: challenge.isChanged
                ? [
                    FilledButton(
                      onPressed: () => Navigator.pop(context, false),
                      child: const Text('阻止连接'),
                    ),
                  ]
                : [
                    TextButton(
                      onPressed: () => Navigator.pop(context, false),
                      child: const Text('拒绝'),
                    ),
                    FilledButton(
                      onPressed: () => Navigator.pop(context, true),
                      child: const Text('信任并继续'),
                    ),
                  ],
          ),
        ),
      ) ??
      false;
}
