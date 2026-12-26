import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../l10n.dart';
import '../text_tools.dart';
import '../widgets/common.dart';

/// Lets the user write or paste text to send. Returns null if they went back. With `deviceName`
/// it goes to that device next; without, a device has yet to be chosen.
Future<String?> writeText(BuildContext context, {String? deviceName}) =>
    Navigator.of(context).push<String>(
      MaterialPageRoute(
        builder: (_) => WriteTextScreen(deviceName: deviceName),
      ),
    );

/// Text the user has begun to write. Only in memory. Files shared from another app or going back
/// close the screen, and must not take the text with them.
class TextDraftNotifier extends Notifier<String> {
  @override
  String build() => '';

  void keep(String text) => state = text;
}

final textDraftProvider = NotifierProvider<TextDraftNotifier, String>(
  TextDraftNotifier.new,
);

/// A field for the text, and Paste. See [writeText].
class WriteTextScreen extends ConsumerStatefulWidget {
  const WriteTextScreen({this.deviceName, super.key});

  final String? deviceName;

  @override
  ConsumerState<WriteTextScreen> createState() => _WriteTextScreenState();
}

enum _Problem { empty, tooLong }

class _WriteTextScreenState extends ConsumerState<WriteTextScreen> {
  late final TextDraftNotifier _draft;
  late final TextEditingController _controller;
  final _focus = FocusNode();
  _Problem? _problem;

  @override
  void initState() {
    super.initState();
    _draft = ref.read(textDraftProvider.notifier);
    _controller = TextEditingController(text: ref.read(textDraftProvider))
      ..addListener(() => _draft.keep(_controller.text));
  }

  @override
  void dispose() {
    _controller.dispose();
    _focus.dispose();
    super.dispose();
  }

  /// Keeps what was there when a change would make the text too long, rather than cutting it: half a
  /// text is worse than none, and a huge one would freeze the field.
  late final _limit = TextInputFormatter.withFunction((before, after) {
    final tooLong = isTextTooLong(after.text);
    final problem = tooLong ? _Problem.tooLong : null;
    if (problem != _problem) setState(() => _problem = problem);
    return tooLong ? before : after;
  });

  Future<void> _paste() async {
    final copied = (await Clipboard.getData(Clipboard.kTextPlain))?.text;
    if (!mounted || copied == null || copied.isEmpty) return;
    final before = _controller.value;
    final at = before.selection.isValid
        ? before.selection
        : TextSelection.collapsed(offset: before.text.length);
    _controller.value = _limit.formatEditUpdate(
      before,
      TextEditingValue(
        text: before.text.replaceRange(at.start, at.end, copied),
        selection: TextSelection.collapsed(offset: at.start + copied.length),
      ),
    );
    _focus.requestFocus();
  }

  void _finish() {
    if (_controller.text.trim().isEmpty) {
      setState(() => _problem = _Problem.empty);
      _focus.requestFocus();
      return;
    }
    final text = _controller.text;
    _draft.keep('');
    Navigator.of(context).pop(text);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final name = widget.deviceName;
    return Scaffold(
      appBar: AppBar(title: Text(l10n.writeText)),
      body: Readable(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
          child: CallbackShortcuts(
            bindings: {
              // Enter starts a new line, so this is the way to send without the mouse.
              const SingleActivator(LogicalKeyboardKey.enter, control: true):
                  _finish,
            },
            child: TextField(
              controller: _controller,
              focusNode: _focus,
              autofocus: true,
              expands: true,
              maxLines: null,
              keyboardType: TextInputType.multiline,
              textAlignVertical: TextAlignVertical.top,
              inputFormatters: [_limit],
              // It may be a password, which keyboards must not learn.
              enableIMEPersonalizedLearning: false,
              decoration: InputDecoration(
                labelText: l10n.textOrLink,
                alignLabelWithHint: true,
                border: const OutlineInputBorder(),
                errorText: switch (_problem) {
                  null => null,
                  _Problem.empty => l10n.textEmpty,
                  _Problem.tooLong => l10n.textTooLong,
                },
                errorMaxLines: 4,
              ),
            ),
          ),
        ),
      ),
      // Above the keyboard, like the field.
      bottomNavigationBar: Padding(
        padding: EdgeInsets.only(
          bottom: MediaQuery.viewInsetsOf(context).bottom,
        ),
        child: SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: OverflowBar(
              alignment: MainAxisAlignment.end,
              overflowAlignment: OverflowBarAlignment.end,
              spacing: 8,
              overflowSpacing: 8,
              children: [
                OutlinedButton.icon(
                  icon: const Icon(Icons.content_paste),
                  label: Text(l10n.pasteText),
                  onPressed: () => unawaited(_paste()),
                ),
                FilledButton(
                  onPressed: _finish,
                  child: Text(
                    name == null ? l10n.chooseDevice : l10n.sendToDevice(name),
                    // Device names can be long, and another device chose this one.
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
