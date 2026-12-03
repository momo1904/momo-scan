import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';
import 'package:material_ui/material_ui.dart';
import 'package:share_plus/share_plus.dart';

import 'image_tools.dart';
import 'models.dart';
import 'storage.dart';

/// View a saved document: page images, share PDF with compression options,
/// OCR a page, rename, delete.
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
  bool _shareBusy = false;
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

  String _formatBytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(0)} KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }

  Future<void> _sharePdf() async {
    if (_shareBusy) return;
    final defaultPdf = await widget.storage.pdfFile(widget.document);
    final exists = await defaultPdf.exists();
    final currentSize = exists ? await defaultPdf.length() : null;
    if (!mounted) return;

    final chosen = await showModalBottomSheet<PdfQuality>(
      context: context,
      isScrollControlled: true,
      builder: (sheetContext) => SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Share PDF',
                style: Theme.of(sheetContext).textTheme.titleMedium,
              ),
              if (currentSize != null) ...[
                const SizedBox(height: 4),
                Text(
                  'Saved PDF size: ${_formatBytes(currentSize)}',
                  style: Theme.of(sheetContext).textTheme.bodySmall,
                ),
              ],
              const SizedBox(height: 12),
              ListTile(
                leading: const Icon(Icons.bolt_outlined),
                title: Text(PdfQuality.medium.label),
                subtitle: const Text('~200 DPI · Balanced clarity and file size'),
                onTap: () => Navigator.pop(sheetContext, PdfQuality.medium),
              ),
              ListTile(
                leading: const Icon(Icons.high_quality_outlined),
                title: Text(PdfQuality.high.label),
                subtitle: const Text('Sharpest print quality · Larger file'),
                onTap: () => Navigator.pop(sheetContext, PdfQuality.high),
              ),
              ListTile(
                leading: const Icon(Icons.compress),
                title: Text(PdfQuality.low.label),
                subtitle: const Text('~150 DPI · Smallest upload size'),
                onTap: () => Navigator.pop(sheetContext, PdfQuality.low),
              ),
            ],
          ),
        ),
      ),
    );
    if (chosen == null || !mounted) return;

    setState(() => _shareBusy = true);
    try {
      File fileToShare = defaultPdf;
      if (!exists || chosen != PdfQuality.medium) {
        final pageBytes = <Uint8List>[];
        for (var i = 0; i < widget.document.pageCount; i++) {
          final f = await _pageFileAt(i);
          pageBytes.add(await f.readAsBytes());
        }
        final pdfBytes = await compute(
          _buildPdfWithQualityJob,
          _PdfQualityJob(pageBytes, chosen),
        );
        final dir = await widget.storage.documentDir(widget.document.id);
        fileToShare = File('${dir.path}/share_${chosen.name}.pdf');
        await fileToShare.writeAsBytes(pdfBytes);
      }
      if (!mounted) return;
      await SharePlus.instance.share(
        ShareParams(
          files: [XFile(fileToShare.path)],
          subject: _name,
          text: _name,
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Sharing failed: $e')),
      );
    } finally {
      if (mounted) setState(() => _shareBusy = false);
    }
  }

  Future<void> _extractText() async {
    setState(() => _ocrBusy = true);
    try {
      final file = await _pageFileAt(_current);
      final input = InputImage.fromFilePath(file.path);
      // Note: google_mlkit_text_recognition 1.0.3 supports latin, chinese,
      // devanagari, japanese, and korean on-device (Arabic script is not yet
      // provided by the ML Kit on-device text recognition enum).
      final recognizer = TextRecognizer(script: TextRecognitionScript.latin);
      final result = await recognizer.processImage(input);
      await recognizer.close();
      if (!mounted) return;
      final text = result.text.trim();
      await showDialog<void>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('Extracted text (Latin)'),
          content: SingleChildScrollView(
            child: SelectableText(
              text.isEmpty ? 'No Latin text recognized on this page.' : text,
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('Close'),
            ),
            if (text.isNotEmpty)
              TextButton.icon(
                onPressed: () async {
                  Navigator.pop(dialogContext);
                  await SharePlus.instance.share(
                    ShareParams(text: text, subject: _name),
                  );
                },
                icon: const Icon(Icons.share_outlined),
                label: const Text('Share'),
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
            onPressed: _shareBusy ? null : _sharePdf,
            icon: _shareBusy
                ? const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.share_outlined),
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
          PopupMenuButton<String>(
            tooltip: 'Document options',
            onSelected: (value) {
              if (value == 'rename') {
                _rename();
              } else if (value == 'delete') {
                _delete();
              }
            },
            itemBuilder: (context) => const [
              PopupMenuItem(
                value: 'rename',
                child: ListTile(
                  leading: Icon(Icons.edit_outlined),
                  title: Text('Rename'),
                  contentPadding: EdgeInsets.zero,
                ),
              ),
              PopupMenuItem(
                value: 'delete',
                child: ListTile(
                  leading: Icon(Icons.delete_outline),
                  title: Text('Delete'),
                  contentPadding: EdgeInsets.zero,
                ),
              ),
            ],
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
            top: false,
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

class _PdfQualityJob {
  final List<Uint8List> pages;
  final PdfQuality quality;

  const _PdfQualityJob(this.pages, this.quality);
}

Future<Uint8List> _buildPdfWithQualityJob(_PdfQualityJob job) {
  return PdfBuilder.buildFromBytes(job.pages, quality: job.quality);
}
