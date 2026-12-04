import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../models/script_model.dart';
import '../theme/app_theme.dart';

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

    return Scaffold(
      appBar: AppBar(
        leadingWidth: 58,
        leading: Padding(
          padding: const EdgeInsets.only(left: 14),
          child: Center(
            child: Material(
              color: AppTheme.surfaceElevated,
              shape: const CircleBorder(
                side: BorderSide(color: AppTheme.hairline),
              ),
              child: InkWell(
                customBorder: const CircleBorder(),
                onTap: () => Navigator.of(context).pop(),
                child: const Padding(
                  padding: EdgeInsets.all(8),
                  child: Icon(
                    Icons.arrow_back_ios_new_rounded,
                    size: 16,
                    color: AppTheme.inkPrimary,
                  ),
                ),
              ),
            ),
          ),
        ),
        title: Text(
          isEditing ? 'Edit Script' : 'New Script',
          style: const TextStyle(
            fontSize: 17,
            fontWeight: FontWeight.w700,
            letterSpacing: -0.2,
          ),
        ),
        actions: [
          Material(
            color: AppTheme.surfaceElevated,
            shape: const StadiumBorder(
              side: BorderSide(color: AppTheme.hairline),
            ),
            child: InkWell(
              customBorder: const StadiumBorder(),
              onTap: _pasteFromClipboard,
              child: const Padding(
                padding: EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.content_paste_rounded,
                      size: 14,
                      color: AppTheme.accentPeach,
                    ),
                    SizedBox(width: 5),
                    Text(
                      'Paste',
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: AppTheme.inkPrimary,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(width: 8),
          FilledButton(
            onPressed: () => _submit(openStudio: false),
            style: FilledButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              minimumSize: const Size(0, 34),
            ),
            child: const Text('Save'),
          ),
          const SizedBox(width: 14),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(22, 6, 22, 6),
              child: Row(
                children: [
                  Container(
                    width: 6,
                    height: 6,
                    decoration: const BoxDecoration(
                      color: AppTheme.accentMint,
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    '${preview.wordCount} words',
                    style: const TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: AppTheme.inkMuted,
                    ),
                  ),
                  const Padding(
                    padding: EdgeInsets.symmetric(horizontal: 6),
                    child: Text(
                      '·',
                      style: TextStyle(
                        color: AppTheme.inkMuted,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  Text(
                    preview.formattedReadTime,
                    style: const TextStyle(
                      fontSize: 12.5,
                      color: AppTheme.inkMuted,
                    ),
                  ),
                  const Spacer(),
                  if (_contentController.text.isNotEmpty)
                    TextButton(
                      onPressed: () {
                        _contentController.clear();
                      },
                      style: TextButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        foregroundColor: AppTheme.inkMuted,
                      ),
                      child: const Text('Clear'),
                    ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(22, 10, 22, 4),
              child: TextField(
                controller: _titleController,
                textInputAction: TextInputAction.next,
                style: const TextStyle(
                  fontSize: 23,
                  fontWeight: FontWeight.w700,
                  letterSpacing: -0.4,
                  color: AppTheme.inkPrimary,
                ),
                decoration: InputDecoration(
                  hintText: 'Title your script...',
                  hintStyle: TextStyle(
                    color: AppTheme.inkMuted.withValues(alpha: 0.45),
                    fontWeight: FontWeight.w600,
                  ),
                  border: InputBorder.none,
                ),
              ),
            ),
            Divider(
              height: 1,
              indent: 22,
              endIndent: 22,
              color: Colors.white.withValues(alpha: 0.06),
            ),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(22, 10, 22, 14),
                child: TextField(
                  controller: _contentController,
                  maxLines: null,
                  expands: true,
                  textAlignVertical: TextAlignVertical.top,
                  style: const TextStyle(
                    fontSize: 16.5,
                    height: 1.65,
                    color: AppTheme.inkPrimary,
                  ),
                  decoration: InputDecoration(
                    hintText:
                        'Write or paste your lines here...\n\nTip: Blank lines create cozy breathing pauses on the teleprompter.',
                    hintStyle: TextStyle(
                      color: AppTheme.inkMuted.withValues(alpha: 0.40),
                      height: 1.55,
                    ),
                    border: InputBorder.none,
                  ),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
              child: SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  onPressed: () => _submit(openStudio: true),
                  icon: const Icon(
                    Icons.fiber_manual_record_rounded,
                    size: 14,
                    color: AppTheme.accentPeach,
                  ),
                  label: const Text(
                    'Save & Open Studio',
                    style: TextStyle(
                      fontWeight: FontWeight.w700,
                      color: AppTheme.inkPrimary,
                    ),
                  ),
                  style: OutlinedButton.styleFrom(
                    backgroundColor: AppTheme.surfaceElevated,
                    side: const BorderSide(color: AppTheme.hairline),
                    padding: const EdgeInsets.symmetric(vertical: 15),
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
