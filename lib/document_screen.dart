import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';
import 'package:share_plus/share_plus.dart';

import 'models.dart';
import 'storage.dart';

/// View a saved document: page images, share PDF, OCR a page, delete.
class DocumentScreen extends StatefulWidget {
  final ScanDocument document;
  final ScanStorage storage;

  const DocumentScreen({
    super.key,
    required this.document,
    required this.storage,
  });

  @override
  State<DocumentScreen> createState() => _DocumentScreenState();
}

class _DocumentScreenState extends State<DocumentScreen> {
  int _current = 0;
  bool _ocrBusy = false;
  late String _name;
  bool _nameChanged = false;

  @override
  void initState() {
    super.initState();
    _name = widget.document.name;
  }

  Future<void> _rename() async {
    final controller = TextEditingController(text: _name);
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
    if (newName == null || newName.isEmpty || newName == _name) return;
    await widget.storage.renameDocument(widget.document.id, newName);
    if (!mounted) return;
    setState(() {
      _name = newName;
      _nameChanged = true;
    });
  }

  Future<File> _pageFileAt(int index) {
    return widget.storage
        .pageFile(widget.document.id, widget.document.pages[index]);
  }

  Future<void> _sharePdf() async {
    final pdf = await widget.storage.pdfFile(widget.document);
    if (!mounted) return;
    await SharePlus.instance.share(
      ShareParams(files: [XFile(pdf.path)], subject: _name, text: _name),
    );
  }

  Future<void> _extractText() async {
    setState(() => _ocrBusy = true);
    try {
      final file = await _pageFileAt(_current);
      final input = InputImage.fromFilePath(file.path);
      // Latin script covers English. TODO: add an Arabic-script recognizer
      // option (TextRecognitionScript.arabic) with a language picker.
      final recognizer = TextRecognizer(script: TextRecognitionScript.latin);
      final result = await recognizer.processImage(input);
      await recognizer.close();
      if (!mounted) return;
      final text = result.text.trim();
      await showDialog<void>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('Extracted text'),
          content: SingleChildScrollView(
            child: SelectableText(
              text.isEmpty ? 'No text recognized on this page.' : text,
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('Close'),
            ),
            if (text.isNotEmpty)
              FilledButton.icon(
                onPressed: () async {
                  await Clipboard.setData(ClipboardData(text: text));
                  if (dialogContext.mounted) Navigator.pop(dialogContext);
                  if (mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('Text copied')),
                    );
                  }
                },
                icon: const Icon(Icons.copy),
                label: const Text('Copy'),
              ),
          ],
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Text extraction failed: $e')),
      );
    } finally {
      if (mounted) setState(() => _ocrBusy = false);
    }
  }

  Future<void> _delete() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Delete document?'),
        content: Text('"$_name" will be deleted.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await widget.storage.deleteDocument(widget.document);
    if (!mounted) return;
    Navigator.pop(context, true);
  }

  @override
  Widget build(BuildContext context) {
    final doc = widget.document;
    return Scaffold(
      appBar: AppBar(
        leading: BackButton(
          onPressed: () => Navigator.pop(context, _nameChanged),
        ),
        title: Text(_name, overflow: TextOverflow.ellipsis),
        actions: [
          IconButton(
            onPressed: _rename,
            icon: const Icon(Icons.edit_outlined),
            tooltip: 'Rename',
          ),
          IconButton(
            onPressed: _sharePdf,
            icon: const Icon(Icons.share_outlined),
            tooltip: 'Share PDF',
          ),
          IconButton(
            onPressed: _ocrBusy ? null : _extractText,
            icon: _ocrBusy
                ? const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.text_snippet_outlined),
            tooltip: 'Extract text (OCR)',
          ),
          IconButton(
            onPressed: _delete,
            icon: const Icon(Icons.delete_outline),
            tooltip: 'Delete',
          ),
        ],
      ),
      body: Column(
        children: [
          Expanded(
            child: PageView.builder(
              itemCount: doc.pageCount,
              onPageChanged: (i) => setState(() => _current = i),
              itemBuilder: (context, i) => FutureBuilder<File>(
                future: _pageFileAt(i),
                builder: (context, snapshot) {
                  if (!snapshot.hasData) {
                    return const Center(child: CircularProgressIndicator());
                  }
                  return InteractiveViewer(
                    child: Center(
                      child: Image.file(snapshot.data!, fit: BoxFit.contain),
                    ),
                  );
                },
              ),
            ),
          ),
          SafeArea(
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 10),
              child: Text('Page ${_current + 1} of ${doc.pageCount}'),
            ),
          ),
        ],
      ),
    );
  }
}
