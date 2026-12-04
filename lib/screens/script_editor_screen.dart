import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import '../models/script_model.dart';

class ScriptEditorResult {
  final ScriptModel script;
  final bool openStudio;

  const ScriptEditorResult({
    required this.script,
    this.openStudio = false,
  });
}

class ScriptEditorScreen extends StatefulWidget {
  final ScriptModel? existingScript;
  final String? initialContent;

  const ScriptEditorScreen({
    super.key,
    this.existingScript,
    this.initialContent,
  });

  @override
  State<ScriptEditorScreen> createState() => _ScriptEditorScreenState();
}

class _ScriptEditorScreenState extends State<ScriptEditorScreen> {
  late final TextEditingController _titleController;
  late final TextEditingController _contentController;

  @override
  void initState() {
    super.initState();
    _titleController = TextEditingController(
      text: widget.existingScript?.title ?? '',
    );
    _contentController = TextEditingController(
      text: widget.existingScript?.content ?? widget.initialContent ?? '',
    );
    if (widget.existingScript == null &&
        _titleController.text.isEmpty &&
        _contentController.text.isNotEmpty) {
      _titleController.text = _deriveTitle(_contentController.text);
    }
    _contentController.addListener(_onContentChanged);
  }

  @override
  void dispose() {
    _contentController.removeListener(_onContentChanged);
    _titleController.dispose();
    _contentController.dispose();
    super.dispose();
  }

  void _onContentChanged() {
    setState(() {});
  }

  ScriptModel _buildPreviewModel() {
    final now = DateTime.now();
    return ScriptModel(
      id: widget.existingScript?.id ?? now.microsecondsSinceEpoch.toString(),
      title: _titleController.text.trim(),
      content: _contentController.text,
      createdAt: widget.existingScript?.createdAt ?? now,
      updatedAt: now,
    );
  }

  String _deriveTitle(String text) {
    final firstLine = text
        .split(RegExp(r'\r?\n'))
        .map((line) => line.trim())
        .firstWhere((line) => line.isNotEmpty, orElse: () => '');
    if (firstLine.isEmpty) {
      return 'Untitled Script';
    }
    const maxLen = 44;
    if (firstLine.length <= maxLen) {
      return firstLine;
    }
    return '${firstLine.substring(0, maxLen).trimRight()}...';
  }

  Future<void> _pasteFromClipboard() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final clipText = data?.text?.trim() ?? '';
    if (!mounted) {
      return;
    }
    if (clipText.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Clipboard does not contain text.')),
      );
      return;
    }

    final current = _contentController.text;
    final selection = _contentController.selection;
    String nextText;
    int nextCursor;

    if (current.trim().isEmpty) {
      nextText = clipText;
      nextCursor = clipText.length;
    } else if (selection.isValid &&
        selection.start >= 0 &&
        selection.end <= current.length) {
      nextText = current.replaceRange(selection.start, selection.end, clipText);
      nextCursor = selection.start + clipText.length;
    } else {
      final separator = current.endsWith('\n') ? '\n' : '\n\n';
      nextText = '$current$separator$clipText';
      nextCursor = nextText.length;
    }

    _contentController.value = TextEditingValue(
      text: nextText,
      selection: TextSelection.collapsed(offset: nextCursor),
    );

    if (_titleController.text.trim().isEmpty) {
      _titleController.text = _deriveTitle(nextText);
    }

    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Pasted text from clipboard.')),
    );
  }

  void _submit({required bool openStudio}) {
    final trimmedContent = _contentController.text.trim();
    if (trimmedContent.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Please enter or paste script text before saving.'),
        ),
      );
      return;
    }

    final rawTitle = _titleController.text.trim();
    final now = DateTime.now();
    final saved = ScriptModel(
      id: widget.existingScript?.id ?? now.microsecondsSinceEpoch.toString(),
      title: rawTitle.isEmpty ? _deriveTitle(trimmedContent) : rawTitle,
      content: trimmedContent,
      createdAt: widget.existingScript?.createdAt ?? now,
      updatedAt: now,
    );

    Navigator.of(context).pop(
      ScriptEditorResult(script: saved, openStudio: openStudio),
    );
  }

  @override
  Widget build(BuildContext context) {
    final preview = _buildPreviewModel();
    final isEditing = widget.existingScript != null;
    final colorScheme = Theme.of(context).colorScheme;

    return Scaffold(
      appBar: AppBar(
        title: Text(isEditing ? 'Edit Script' : 'New Script'),
        actions: [
          TextButton.icon(
            onPressed: _pasteFromClipboard,
            icon: const Icon(Icons.content_paste_rounded, size: 18),
            label: const Text('Paste'),
          ),
          const SizedBox(width: 4),
          FilledButton(
            onPressed: () => _submit(openStudio: false),
            child: const Text('Save'),
          ),
          const SizedBox(width: 12),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: [
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
              decoration: BoxDecoration(
                color: colorScheme.surfaceContainerHighest.withValues(alpha: 0.35),
                border: Border(
                  bottom: BorderSide(
                    color: Colors.white.withValues(alpha: 0.08),
                  ),
                ),
              ),
              child: Row(
                children: [
                  _MetadataPill(
                    icon: Icons.notes_rounded,
                    label: '${preview.wordCount} words',
                  ),
                  const SizedBox(width: 10),
                  _MetadataPill(
                    icon: Icons.schedule_rounded,
                    label: preview.formattedReadTime,
                  ),
                  const Spacer(),
                  if (_contentController.text.isNotEmpty)
                    TextButton(
                      onPressed: () {
                        _contentController.clear();
                      },
                      style: TextButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        foregroundColor: Colors.white70,
                      ),
                      child: const Text('Clear'),
                    ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 4),
              child: TextField(
                controller: _titleController,
                textInputAction: TextInputAction.next,
                style: const TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.w700,
                ),
                decoration: InputDecoration(
                  hintText: 'Script title (optional)',
                  hintStyle: TextStyle(
                    color: Colors.white.withValues(alpha: 0.4),
                    fontWeight: FontWeight.w500,
                  ),
                  border: InputBorder.none,
                ),
              ),
            ),
            Divider(
              height: 1,
              indent: 16,
              endIndent: 16,
              color: Colors.white.withValues(alpha: 0.08),
            ),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                child: TextField(
                  controller: _contentController,
                  maxLines: null,
                  expands: true,
                  textAlignVertical: TextAlignVertical.top,
                  style: const TextStyle(
                    fontSize: 16,
                    height: 1.55,
                  ),
                  decoration: InputDecoration(
                    hintText:
                        'Write or paste your teleprompter script here...\n\nTip: Separate paragraphs with blank lines for natural visual pacing.',
                    hintStyle: TextStyle(
                      color: Colors.white.withValues(alpha: 0.35),
                      height: 1.5,
                    ),
                    border: InputBorder.none,
                  ),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
              child: SizedBox(
                width: double.infinity,
                child: FilledButton.tonalIcon(
                  onPressed: () => _submit(openStudio: true),
                  icon: const Icon(Icons.videocam_rounded),
                  label: const Text('Save & Open Studio'),
                  style: FilledButton.styleFrom(
                    padding: const EdgeInsets.symmetric(vertical: 14),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _MetadataPill extends StatelessWidget {
  final IconData icon;
  final String label;

  const _MetadataPill({
    required this.icon,
    required this.label,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.07),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 14, color: const Color(0xFF38BDF8)),
          const SizedBox(width: 6),
          Text(
            label,
            style: const TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
              color: Colors.white70,
            ),
          ),
        ],
      ),
    );
  }
}
