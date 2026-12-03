import 'dart:convert';

/// Metadata for one scanned document stored on the device.
class ScanDocument {
  final String id;
  final String name;
  final DateTime createdAt;

  /// File names (relative to the document folder) of the page images.
  final List<String> pages;

  /// File name of the generated PDF inside the document folder.
  final String pdfFileName;

  const ScanDocument({
    required this.id,
    required this.name,
    required this.createdAt,
    required this.pages,
    required this.pdfFileName,
  });

  int get pageCount => pages.length;

  ScanDocument copyWith({String? name}) {
    return ScanDocument(
      id: id,
      name: name ?? this.name,
      createdAt: createdAt,
      pages: pages,
      pdfFileName: pdfFileName,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'createdAt': createdAt.toIso8601String(),
        'pages': pages,
        'pdfFileName': pdfFileName,
      };

  factory ScanDocument.fromJson(Map<String, dynamic> json) {
    return ScanDocument(
      id: json['id'] as String,
      name: json['name'] as String,
      createdAt: DateTime.parse(json['createdAt'] as String),
      pages: (json['pages'] as List).map((e) => e.toString()).toList(),
      pdfFileName: json['pdfFileName'] as String,
    );
  }

  static List<ScanDocument> decodeList(String source) {
    final raw = jsonDecode(source) as List;
    return raw
        .map((e) => ScanDocument.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  static String encodeList(List<ScanDocument> docs) {
    return jsonEncode(docs.map((d) => d.toJson()).toList());
  }
}
