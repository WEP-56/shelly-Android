import 'package:flutter/material.dart';

/// Asks for one line of text. Returns the trimmed input, or null when the dialog
/// is dismissed; callers decide what an empty string means.
Future<String?> promptForText(
  BuildContext context, {
  required String title,
  String initial = '',
  String? hint,
  int? maxLength,
}) {
  return showDialog<String>(
    context: context,
    builder: (context) => _TextPromptDialog(
      title: title,
      initial: initial,
      hint: hint,
      maxLength: maxLength,
    ),
  );
}

/// The dialog owns its [TextEditingController].
///
/// `showDialog` completes on pop while this subtree is still mounted for the exit
/// transition, so a controller disposed right after that await is torn down under
/// a live [TextField]: the field rebuilds, re-subscribes to
/// `Listenable.merge([focusNode, controller])` and trips "A ChangeNotifier was
/// used after being disposed", which then leaves the render tree inconsistent.
/// Owning it here means it dies with the route.
class _TextPromptDialog extends StatefulWidget {
  const _TextPromptDialog({
    required this.title,
    required this.initial,
    required this.hint,
    required this.maxLength,
  });

  final String title;
  final String initial;
  final String? hint;
  final int? maxLength;

  @override
  State<_TextPromptDialog> createState() => _TextPromptDialogState();
}

class _TextPromptDialogState extends State<_TextPromptDialog> {
  late final _controller = TextEditingController(text: widget.initial);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() => Navigator.pop(context, _controller.text.trim());

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.title),
      content: TextField(
        controller: _controller,
        autofocus: true,
        maxLength: widget.maxLength,
        onSubmitted: (_) => _submit(),
        decoration: InputDecoration(
          hintText: widget.hint,
          border: const OutlineInputBorder(),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(onPressed: _submit, child: const Text('保存')),
      ],
    );
  }
}
