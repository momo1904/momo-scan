import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'models.dart';

/// Local storage for scanned documents.
///
/// Layout inside the app documents directory:
///   scans/
///     index.json            -> list of ScanDocument metadata
///     `<docId>/`
///       page_001.jpg ...    -> page images
///       document.pdf        -> generated PDF
class ScanStorage {
  static const _rootName = 'scans';
  static const _indexName = 'index.json';

  Future<Directory> _root() async {
    final base = await getApplicationDocumentsDirectory();
    final dir = Directory(p.join(base.path, _rootName));
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  Future<File> _indexFile() async {
    final root = await _root();
    return File(p.join(root.path, _indexName));
  }

  Future<Directory> documentDir(String docId) async {
    final root = await _root();
    final dir = Directory(p.join(root.path, docId));
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  Future<File> pageFile(String docId, String fileName) async {
    final dir = await documentDir(docId);
    return File(p.join(dir.path, fileName));
  }

  Future<File> pdfFile(ScanDocument doc) async {
    final dir = await documentDir(doc.id);
    return File(p.join(dir.path, doc.pdfFileName));
  }

  Future<List<ScanDocument>> loadDocuments() async {
    final file = await _indexFile();
    if (!await file.exists()) return [];
    try {
      final docs = ScanDocument.decodeList(await file.readAsString());
      docs.sort((a, b) => b.createdAt.compareTo(a.createdAt));
      return docs;
    } catch (_) {
      return [];
    }
  }

  Future<void> _saveIndex(List<ScanDocument> docs) async {
    final file = await _indexFile();
    await file.writeAsString(ScanDocument.encodeList(docs));
  }

  Future<void> addDocument(ScanDocument doc) async {
    final docs = await loadDocuments();
    docs.add(doc);
    await _saveIndex(docs);
  }

  Future<void> renameDocument(String id, String newName) async {
    final docs = await loadDocuments();
    final updated = docs
        .map((d) => d.id == id ? d.copyWith(name: newName) : d)
        .toList();
    await _saveIndex(updated);
  }

  Future<void> deleteDocument(ScanDocument doc) async {
    final docs = await loadDocuments();
    docs.removeWhere((d) => d.id == doc.id);
    await _saveIndex(docs);
    final dir = await documentDir(doc.id);
    if (await dir.exists()) {
      await dir.delete(recursive: true);
    }
  }
}
