import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import '../models/script_model.dart';
import '../services/storage_service.dart';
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
          content: Text('Clipboard is empty. Copy a script first or tap New Script.'),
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
        title: const Text('Delete Script?'),
        content: Text(
          'Delete "${script.title}"? You can undo right after deleting.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: const Color(0xFFEF4444),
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
        content: Text('Deleted "${script.title}"'),
        action: SnackBarAction(
          label: 'Undo',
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
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'VoicePrompter',
              style: TextStyle(fontWeight: FontWeight.w800, letterSpacing: -0.3),
            ),
            if (!_isLoading)
              Text(
                _scripts.length == 1
                    ? '1 script ready'
                    : '${_scripts.length} scripts ready',
                style: const TextStyle(
                  fontSize: 12,
                  color: Colors.white60,
                  fontWeight: FontWeight.w500,
                ),
              ),
          ],
        ),
        actions: [
          IconButton(
            tooltip: 'Paste script from clipboard',
            onPressed: _pasteAsNewScript,
            icon: const Icon(Icons.content_paste_go_rounded),
          ),
          const SizedBox(width: 6),
        ],
      ),
      body: _isLoading
          ? const Center(child: CircularProgressIndicator())
          : _scripts.isEmpty
              ? _buildEmptyState()
              : ListView.separated(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 96),
                  itemCount: _scripts.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 12),
                  itemBuilder: (context, index) {
                    final script = _scripts[index];
                    return _ScriptCard(
                      script: script,
                      onRecord: () => _openStudio(script),
                      onEdit: () => _openEditor(existing: script),
                      onDelete: () => _confirmAndDelete(script),
                    );
                  },
                ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _openEditor(),
        icon: const Icon(Icons.add_rounded),
        label: const Text('New Script'),
      ),
    );
  }

  Widget _buildEmptyState() {
    return SafeArea(
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(28),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                padding: const EdgeInsets.all(18),
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: const Color(0xFF38BDF8).withValues(alpha: 0.14),
                ),
                child: const Icon(
                  Icons.subtitles_rounded,
                  size: 44,
                  color: Color(0xFF38BDF8),
                ),
              ),
              const SizedBox(height: 18),
              const Text(
                'No Scripts Yet',
                style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 8),
              const Text(
                'Write a new script or paste text directly from your clipboard to start recording with live voice tracking.',
                textAlign: TextAlign.center,
                style: TextStyle(color: Colors.white70, height: 1.45),
              ),
              const SizedBox(height: 22),
              Wrap(
                spacing: 12,
                runSpacing: 10,
                alignment: WrapAlignment.center,
                children: [
                  FilledButton.icon(
                    onPressed: () => _openEditor(),
                    icon: const Icon(Icons.edit_note_rounded),
                    label: const Text('Create Script'),
                  ),
                  OutlinedButton.icon(
                    onPressed: _pasteAsNewScript,
                    icon: const Icon(Icons.content_paste_rounded),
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
  final VoidCallback onRecord;
  final VoidCallback onEdit;
  final VoidCallback onDelete;

  const _ScriptCard({
    required this.script,
    required this.onRecord,
    required this.onEdit,
    required this.onDelete,
  });

  @override
  Widget build(BuildContext context) {
    final previewText = script.content.replaceAll(RegExp(r'\s+'), ' ').trim();

    return Card(
      child: InkWell(
        borderRadius: BorderRadius.circular(18),
        onTap: onEdit,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Text(
                      script.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  IconButton(
                    tooltip: 'Delete script',
                    onPressed: onDelete,
                    icon: const Icon(
                      Icons.delete_outline_rounded,
                      size: 20,
                      color: Colors.white54,
                    ),
                    visualDensity: VisualDensity.compact,
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(
                      minWidth: 32,
                      minHeight: 32,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                previewText,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 14,
                  color: Colors.white70,
                  height: 1.45,
                ),
              ),
              const SizedBox(height: 14),
              Row(
                children: [
                  _StatChip(
                    icon: Icons.notes_rounded,
                    label: '${script.wordCount} words',
                  ),
                  const SizedBox(width: 8),
                  _StatChip(
                    icon: Icons.schedule_rounded,
                    label: script.formattedReadTime,
                  ),
                  const Spacer(),
                  TextButton(
                    onPressed: onEdit,
                    child: const Text('Edit'),
                  ),
                  const SizedBox(width: 4),
                  FilledButton.icon(
                    onPressed: onRecord,
                    icon: const Icon(Icons.videocam_rounded, size: 18),
                    label: const Text('Record'),
                    style: FilledButton.styleFrom(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 10,
                      ),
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

class _StatChip extends StatelessWidget {
  final IconData icon;
  final String label;

  const _StatChip({
    required this.icon,
    required this.label,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 13, color: const Color(0xFF38BDF8)),
          const SizedBox(width: 5),
          Text(
            label,
            style: const TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: Colors.white70,
            ),
          ),
        ],
      ),
    );
  }
}
