import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import 'camera_screen.dart';
import 'document_screen.dart';
import 'edit_screen.dart';
import 'image_tools.dart';
import 'models.dart';
import 'storage.dart';

/// Home screen: list of saved documents + start-scan button.
class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  final ScanStorage _storage = ScanStorage();
  List<ScanDocument> _docs = [];
  String _query = '';
  bool _searching = false;
  bool _loading = true;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _reload();
  }

  Future<void> _reload() async {
    final docs = await _storage.loadDocuments();
    if (!mounted) return;
    setState(() {
      _docs = docs;
      _loading = false;
    });
  }

  Future<void> _startScan() async {
    final first = await Navigator.push<File>(
      context,
      MaterialPageRoute(builder: (_) => const CameraScreen()),
    );
    if (first == null || !mounted) return;

    final pages = await Navigator.push<List<Uint8List>>(
      context,
      MaterialPageRoute(builder: (_) => EditScreen(firstPage: first)),
    );
    if (pages == null || pages.isEmpty || !mounted) return;

    final name = await _askName();
    if (name == null || !mounted) return;

    setState(() => _saving = true);
    try {
      await _saveDocument(name, pages);
      await _reload();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Document saved')),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Saving failed: $e')),
      );
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<String?> _askName() {
    final now = DateTime.now();
    final suggested =
        'Scan ${now.year}-${_two(now.month)}-${_two(now.day)} ${_two(now.hour)}:${_two(now.minute)}';
    final controller = TextEditingController(text: suggested);
    return showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Save document'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(labelText: 'Document name'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () {
              final value = controller.text.trim();
              Navigator.pop(
                dialogContext,
                value.isEmpty ? suggested : value,
              );
            },
            child: const Text('Save'),
          ),
        ],
      ),
    );
  }

  static String _two(int n) => n.toString().padLeft(2, '0');

  Future<void> _saveDocument(String name, List<Uint8List> pages) async {
    final id = DateTime.now().millisecondsSinceEpoch.toString();
    final dir = await _storage.documentDir(id);

    final pageNames = <String>[];
    for (var i = 0; i < pages.length; i++) {
      final fileName = 'page_${(i + 1).toString().padLeft(3, '0')}.jpg';
      final file = File('${dir.path}/$fileName');
      await file.writeAsBytes(pages[i]);
      pageNames.add(fileName);
    }

    final pdfBytes = await compute(_buildDefaultPdfJob, pages);
    const pdfName = 'document.pdf';
    await File('${dir.path}/$pdfName').writeAsBytes(pdfBytes);

    await _storage.addDocument(
      ScanDocument(
        id: id,
        name: name,
        createdAt: DateTime.now(),
        pages: pageNames,
        pdfFileName: pdfName,
      ),
    );
  }

  Future<void> _openDocument(ScanDocument doc) async {
    final changed = await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (_) => DocumentScreen(document: doc, storage: _storage),
      ),
    );
    if (changed == true) _reload();
  }

  Future<void> _renameDocument(ScanDocument doc) async {
    final controller = TextEditingController(text: doc.name);
    final newName = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Rename document'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(labelText: 'Document name'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () =>
                Navigator.pop(dialogContext, controller.text.trim()),
            child: const Text('Rename'),
          ),
        ],
      ),
    );
    if (newName == null || newName.isEmpty || newName == doc.name) return;
    await _storage.renameDocument(doc.id, newName);
    _reload();
  }

  String _formatDate(DateTime d) =>
      '${d.year}-${_two(d.month)}-${_two(d.day)}  ${_two(d.hour)}:${_two(d.minute)}';

  List<ScanDocument> get _filteredDocs {
    final q = _query.trim().toLowerCase();
    if (q.isEmpty) return _docs;
    return _docs.where((d) => d.name.toLowerCase().contains(q)).toList();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: _searching
            ? TextField(
                autofocus: true,
                decoration: const InputDecoration(
                  hintText: 'Search documents…',
                  border: InputBorder.none,
                ),
                onChanged: (val) => setState(() => _query = val),
              )
            : const Text('MomoScan'),
        actions: [
          if (_docs.isNotEmpty)
            IconButton(
              onPressed: () {
                setState(() {
                  _searching = !_searching;
                  if (!_searching) _query = '';
                });
              },
              icon: Icon(_searching ? Icons.close : Icons.search),
              tooltip: _searching ? 'Close search' : 'Search documents',
            ),
        ],
      ),
      body: SafeArea(
        top: false,
        child: Column(
          children: [
            Expanded(child: _buildBody()),
            // Placeholder space reserved for a future ads banner (~50dp).
            // No ads SDK is integrated yet; ads can slot in here later
            // without redesigning the layout.
            const SizedBox(height: 50),
          ],
        ),
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _saving ? null : _startScan,
        icon: _saving
            ? const SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(
                  color: Colors.white,
                  strokeWidth: 2,
                ),
              )
            : const Icon(Icons.document_scanner_outlined),
        label: Text(_saving ? 'Saving…' : 'Scan'),
      ),
    );
  }

  Widget _buildBody() {
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_docs.isEmpty) {
      return Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.document_scanner_outlined,
                size: 72,
                color: Theme.of(context).colorScheme.primary,
              ),
              const SizedBox(height: 20),
              Text(
                'No documents yet',
                style: Theme.of(context).textTheme.titleLarge,
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 8),
              const Text(
                'Tap Scan to photograph your first document.',
                textAlign: TextAlign.center,
              ),
            ],
          ),
        ),
      );
    }

    final visible = _filteredDocs;
    if (visible.isEmpty) {
      return const Center(child: Text('No matching documents.'));
    }

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 720),
        child: ListView.separated(
          padding: const EdgeInsets.fromLTRB(12, 12, 12, 96),
          itemCount: visible.length,
          separatorBuilder: (_, _) => const SizedBox(height: 8),
          itemBuilder: (context, i) {
            final doc = visible[i];
            return Card(
              child: ListTile(
                leading: _Thumbnail(storage: _storage, doc: doc),
                title: Text(doc.name, overflow: TextOverflow.ellipsis),
                subtitle: Text(
                  '${doc.pageCount} ${doc.pageCount == 1 ? 'page' : 'pages'} · ${_formatDate(doc.createdAt)}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => _openDocument(doc),
                onLongPress: () => _renameDocument(doc),
              ),
            );
          },
        ),
      ),
    );
  }
}

class _Thumbnail extends StatelessWidget {
  final ScanStorage storage;
  final ScanDocument doc;

  const _Thumbnail({required this.storage, required this.doc});

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<File>(
      future: storage.pageFile(doc.id, doc.pages.first),
      builder: (context, snapshot) {
        if (!snapshot.hasData) {
          return const SizedBox(
            width: 44,
            height: 56,
            child: Icon(Icons.description_outlined),
          );
        }
        return ClipRRect(
          borderRadius: BorderRadius.circular(4),
          child: Image.file(
            snapshot.data!,
            width: 44,
            height: 56,
            fit: BoxFit.cover,
          ),
        );
      },
    );
  }
}

Future<Uint8List> _buildDefaultPdfJob(List<Uint8List> pages) {
  return PdfBuilder.buildFromBytes(pages, quality: PdfQuality.medium);
}
