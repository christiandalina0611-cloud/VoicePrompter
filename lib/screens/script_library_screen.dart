import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../models/script_model.dart';
import '../services/storage_service.dart';
import '../theme/app_theme.dart';
import 'script_editor_screen.dart';
import 'studio_screen.dart';

class ScriptLibraryScreen extends StatefulWidget {
  final StorageService? storageService;

  const ScriptLibraryScreen({
    super.key,
    this.storageService,
  });

  @override
  State<ScriptLibraryScreen> createState() => _ScriptLibraryScreenState();
}

class _ScriptLibraryScreenState extends State<ScriptLibraryScreen> {
  StorageService? _storage;
  List<ScriptModel> _scripts = <ScriptModel>[];
  bool _isLoading = true;

  @override
  void initState() {
    super.initState();
    _initAndLoad();
  }

  Future<void> _initAndLoad() async {
    final storage = widget.storageService ?? await StorageService.create();
    final loaded = await storage.loadScripts();
    if (!mounted) {
      return;
    }
    setState(() {
      _storage = storage;
      _scripts = loaded;
      _isLoading = false;
    });
  }

  Future<void> _openEditor({
    ScriptModel? existing,
    String? initialContent,
  }) async {
    final result = await Navigator.of(context).push<ScriptEditorResult>(
      MaterialPageRoute(
        builder: (_) => ScriptEditorScreen(
          existingScript: existing,
          initialContent: initialContent,
        ),
      ),
    );

    if (result == null || _storage == null) {
      return;
    }

    final updated = await _storage!.upsertScript(result.script);
    if (!mounted) {
      return;
    }
    setState(() {
      _scripts = updated;
    });

    if (result.openStudio) {
      await _openStudio(result.script);
    }
  }

  Future<void> _pasteAsNewScript() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final clipText = data?.text?.trim() ?? '';
    if (!mounted) {
      return;
    }
    if (clipText.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Clipboard is empty — copy a script first or tap New Script.',
          ),
        ),
      );
      return;
    }
    await _openEditor(initialContent: clipText);
  }

  Future<void> _openStudio(ScriptModel script) async {
    final storage = _storage ?? await StorageService.create();
    if (!mounted) {
      return;
    }
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => StudioScreen(
          script: script,
          storageService: storage,
        ),
      ),
    );
  }

  Future<void> _confirmAndDelete(ScriptModel script) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text(
          'Delete script?',
          style: TextStyle(fontWeight: FontWeight.w700),
        ),
        content: Text(
          'Remove "${script.title}" from your notebook? You can undo right after.',
          style: const TextStyle(color: AppTheme.inkMuted, height: 1.4),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            style: TextButton.styleFrom(foregroundColor: AppTheme.inkMuted),
            child: const Text('Keep'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: AppTheme.recordCoral,
              foregroundColor: Colors.white,
            ),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );

    if (confirmed != true || _storage == null) {
      return;
    }

    final remaining = await _storage!.deleteScript(script.id);
    if (!mounted) {
      return;
    }
    setState(() {
      _scripts = remaining;
    });

    ScaffoldMessenger.of(context).clearSnackBars();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('Removed "${script.title}"'),
        action: SnackBarAction(
          label: 'Undo',
          textColor: AppTheme.accentPeach,
          onPressed: () async {
            final restored = await _storage!.upsertScript(script);
            if (mounted) {
              setState(() {
                _scripts = restored;
              });
            }
          },
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        toolbarHeight: 74,
        titleSpacing: 20,
        title: Row(
          children: [
            Container(
              width: 38,
              height: 38,
              decoration: BoxDecoration(
                color: AppTheme.accentPeach.withValues(alpha: 0.16),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: AppTheme.accentPeach.withValues(alpha: 0.30),
                ),
              ),
              child: const Icon(
                Icons.mic_none_rounded,
                size: 20,
                color: AppTheme.accentPeach,
              ),
            ),
            const SizedBox(width: 12),
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'VoicePrompter',
                  style: TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w700,
                    letterSpacing: -0.5,
                    color: AppTheme.inkPrimary,
                  ),
                ),
                if (!_isLoading)
                  Text(
                    _scripts.length == 1
                        ? '1 script ready'
                        : '${_scripts.length} scripts ready',
                    style: const TextStyle(
                      fontSize: 12.5,
                      color: AppTheme.inkMuted,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
              ],
            ),
          ],
        ),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 16),
            child: Material(
              color: AppTheme.surfaceElevated,
              shape: const StadiumBorder(
                side: BorderSide(color: AppTheme.hairline),
              ),
              child: InkWell(
                customBorder: const StadiumBorder(),
                onTap: _pasteAsNewScript,
                child: const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 13, vertical: 8),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.content_paste_rounded,
                        size: 15,
                        color: AppTheme.accentPeach,
                      ),
                      SizedBox(width: 6),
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
          ),
        ],
      ),
      body: _isLoading
          ? const Center(
              child: CircularProgressIndicator(color: AppTheme.accentPeach),
            )
          : _scripts.isEmpty
              ? _buildEmptyState()
              : ListView.separated(
                  padding: const EdgeInsets.fromLTRB(18, 8, 18, 108),
                  itemCount: _scripts.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 14),
                  itemBuilder: (context, index) {
                    final script = _scripts[index];
                    final dotColor = AppTheme.cardAccentDots[
                        index % AppTheme.cardAccentDots.length];
                    return _ScriptCard(
                      script: script,
                      accentDotColor: dotColor,
                      onRecord: () => _openStudio(script),
                      onEdit: () => _openEditor(existing: script),
                      onDelete: () => _confirmAndDelete(script),
                    );
                  },
                ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _openEditor(),
        icon: const Icon(Icons.add_rounded, size: 20),
        label: const Text(
          'New Script',
          style: TextStyle(fontWeight: FontWeight.w700, letterSpacing: -0.1),
        ),
      ),
    );
  }

  Widget _buildEmptyState() {
    return SafeArea(
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 88,
                height: 88,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: AppTheme.accentPeach.withValues(alpha: 0.10),
                  border: Border.all(
                    color: AppTheme.accentPeach.withValues(alpha: 0.22),
                  ),
                ),
                child: Center(
                  child: Container(
                    width: 58,
                    height: 58,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: AppTheme.accentPeach.withValues(alpha: 0.18),
                    ),
                    child: const Icon(
                      Icons.auto_stories_rounded,
                      size: 28,
                      color: AppTheme.accentPeach,
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 22),
              const Text(
                'Your script notebook is empty',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 19,
                  fontWeight: FontWeight.w700,
                  letterSpacing: -0.3,
                  color: AppTheme.inkPrimary,
                ),
              ),
              const SizedBox(height: 8),
              const Text(
                'Write a fresh take or paste notes from your clipboard to start recording.',
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: AppTheme.inkMuted,
                  height: 1.5,
                  fontSize: 14,
                ),
              ),
              const SizedBox(height: 24),
              Wrap(
                spacing: 10,
                runSpacing: 10,
                alignment: WrapAlignment.center,
                children: [
                  FilledButton.icon(
                    onPressed: () => _openEditor(),
                    icon: const Icon(Icons.edit_note_rounded, size: 19),
                    label: const Text('Create Script'),
                  ),
                  OutlinedButton.icon(
                    onPressed: _pasteAsNewScript,
                    icon: const Icon(Icons.content_paste_rounded, size: 17),
                    label: const Text('Paste Clipboard'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ScriptCard extends StatelessWidget {
  final ScriptModel script;
  final Color accentDotColor;
  final VoidCallback onRecord;
  final VoidCallback onEdit;
  final VoidCallback onDelete;

  const _ScriptCard({
    required this.script,
    required this.accentDotColor,
    required this.onRecord,
    required this.onEdit,
    required this.onDelete,
  });

  @override
  Widget build(BuildContext context) {
    final previewText = script.content.replaceAll(RegExp(r'\s+'), ' ').trim();

    return Card(
      child: InkWell(
        borderRadius: BorderRadius.circular(24),
        onTap: onEdit,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 18, 18, 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Container(
                    width: 8,
                    height: 8,
                    decoration: BoxDecoration(
                      color: accentDotColor,
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      script.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 17.5,
                        fontWeight: FontWeight.w700,
                        letterSpacing: -0.25,
                        color: AppTheme.inkPrimary,
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  IconButton(
                    tooltip: 'Delete script',
                    onPressed: onDelete,
                    icon: const Icon(
                      Icons.close_rounded,
                      size: 18,
                      color: AppTheme.inkMuted,
                    ),
                    visualDensity: VisualDensity.compact,
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(
                      minWidth: 30,
                      minHeight: 30,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Text(
                previewText,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 14,
                  color: AppTheme.inkMuted,
                  height: 1.5,
                ),
              ),
              const SizedBox(height: 16),
              Row(
                children: [
                  Container(
                    width: 5,
                    height: 5,
                    decoration: BoxDecoration(
                      color: accentDotColor.withValues(alpha: 0.7),
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 7),
                  Text(
                    '${script.wordCount} words',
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
                    script.formattedReadTime,
                    style: const TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w500,
                      color: AppTheme.inkMuted,
                    ),
                  ),
                  const Spacer(),
                  TextButton(
                    onPressed: onEdit,
                    style: TextButton.styleFrom(
                      foregroundColor: AppTheme.inkMuted,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 8,
                      ),
                    ),
                    child: const Text(
                      'Edit',
                      style: TextStyle(fontWeight: FontWeight.w600),
                    ),
                  ),
                  const SizedBox(width: 4),
                  FilledButton(
                    onPressed: onRecord,
                    style: FilledButton.styleFrom(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 10,
                      ),
                    ),
                    child: const Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.fiber_manual_record_rounded, size: 12),
                        SizedBox(width: 6),
                        Text('Record'),
                      ],
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
