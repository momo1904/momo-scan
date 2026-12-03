import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import 'camera_screen.dart';
import 'crop_screen.dart';
import 'image_tools.dart';

/// Non-destructive state for one page being edited.
///
/// [originalBytes] and [previewBaseBytes] are never overwritten by filters,
/// rotations, or crops — every render runs cleanly from those source buffers.
class _WorkingPage {
  final Uint8List originalBytes;
  final Uint8List previewBaseBytes;
  final int previewWidth;
  final int previewHeight;

  int quarterTurns = 0;
  CropQuad cropQuad;
  PageFilter filter;
  Uint8List renderedPreviewBytes;
  bool autoCropped;

  _WorkingPage({
    required this.originalBytes,
    required this.previewBaseBytes,
    required this.previewWidth,
    required this.previewHeight,
    required this.renderedPreviewBytes,
    this.cropQuad = CropQuad.full,
    this.filter = PageFilter.blackAndWhite,
    this.autoCropped = false,
  });

  int get orientedPreviewWidth =>
      quarterTurns.isOdd ? previewHeight : previewWidth;

  int get orientedPreviewHeight =>
      quarterTurns.isOdd ? previewWidth : previewHeight;
}

/// Edit screen for a document being scanned.
///
/// Shows the current page, auto-crops and applies adaptive B&W on import while
/// preserving the original bytes, lets the user adjust crop corners, rotate,
/// switch filters non-destructively, add/reorder/delete pages, and export.
class EditScreen extends StatefulWidget {
  final File firstPage;

  const EditScreen({super.key, required this.firstPage});

  @override
  State<EditScreen> createState() => _EditScreenState();
}

class _EditScreenState extends State<EditScreen> {
  final List<_WorkingPage> _pages = [];
  int _current = 0;
  bool _busy = false;
  String? _statusText;

  @override
  void initState() {
    super.initState();
    _loadFirst();
  }

  Future<void> _loadFirst() async {
    final raw = await widget.firstPage.readAsBytes();
    final page = await _importRawPage(raw);
    if (!mounted) return;
    if (page == null) {
      Navigator.pop(context);
      return;
    }
    setState(() => _pages.add(page));
  }

  Future<_WorkingPage?> _importRawPage(Uint8List rawBytes) async {
    final result = await compute(_prepareAndRenderJob, rawBytes);
    if (result == null) return null;
    return _WorkingPage(
      originalBytes: result.originalBytes,
      previewBaseBytes: result.previewBytes,
      previewWidth: result.previewWidth,
      previewHeight: result.previewHeight,
      cropQuad: result.initialQuad,
      filter: PageFilter.blackAndWhite,
      renderedPreviewBytes: result.renderedPreviewBytes,
      autoCropped: !result.initialQuad.isFull,
    );
  }

  _WorkingPage get _page => _pages[_current];

  void _movePage(int delta) {
    final target = _current + delta;
    if (target < 0 || target >= _pages.length) return;
    setState(() {
      final page = _pages.removeAt(_current);
      _pages.insert(target, page);
      _current = target;
    });
  }

  Future<void> _rerenderPreview(_WorkingPage page) async {
    setState(() => _busy = true);
    final rendered = await compute(
      _renderPageJob,
      _RenderJob(
        sourceBytes: page.previewBaseBytes,
        quarterTurns: page.quarterTurns,
        quad: page.cropQuad,
        filter: page.filter,
        jpegQuality: 85,
      ),
    );
    if (!mounted) return;
    setState(() {
      if (rendered != null) {
        page.renderedPreviewBytes = rendered;
      }
      _busy = false;
    });
  }

  Future<void> _applyFilter(PageFilter filter) async {
    if (_busy || _pages.isEmpty) return;
    final page = _page;
    page.filter = filter;
    await _rerenderPreview(page);
  }

  Future<void> _rotate() async {
    if (_busy || _pages.isEmpty) return;
    final page = _page;
    page.quarterTurns = (page.quarterTurns + 1) % 4;
    page.cropQuad = page.cropQuad.rotated90CW();
    await _rerenderPreview(page);
  }

  Future<void> _openCrop() async {
    if (_busy || _pages.isEmpty) return;
    final page = _page;
    setState(() => _busy = true);
    // Show the uncropped, oriented preview image in the crop editor so corners
    // match the exact image area.
    final baseForCrop = page.quarterTurns == 0
        ? page.previewBaseBytes
        : (await compute(
              _renderPageJob,
              _RenderJob(
                sourceBytes: page.previewBaseBytes,
                quarterTurns: page.quarterTurns,
                quad: CropQuad.full,
                filter: PageFilter.original,
                jpegQuality: 86,
              ),
            )) ??
            page.previewBaseBytes;
    if (!mounted) return;
    setState(() => _busy = false);

    final newQuad = await Navigator.push<CropQuad>(
      context,
      MaterialPageRoute(
        builder: (_) => CropScreen(
          imageBytes: baseForCrop,
          imageWidth: page.orientedPreviewWidth,
          imageHeight: page.orientedPreviewHeight,
          initialQuad: page.cropQuad,
        ),
      ),
    );
    if (newQuad == null || !mounted) return;
    page.cropQuad = newQuad;
    page.autoCropped = false;
    await _rerenderPreview(page);
  }

  void _deletePage() {
    if (_busy || _pages.length <= 1) return;
    setState(() {
      _pages.removeAt(_current);
      if (_current >= _pages.length) {
        _current = _pages.length - 1;
      }
    });
  }

  Future<void> _addPage() async {
    final file = await Navigator.push<File>(
      context,
      MaterialPageRoute(builder: (_) => const CameraScreen()),
    );
    if (file == null || !mounted) return;
    setState(() {
      _busy = true;
      _statusText = 'Processing page…';
    });
    final raw = await file.readAsBytes();
    final page = await _importRawPage(raw);
    if (!mounted) return;
    setState(() {
      _busy = false;
      _statusText = null;
      if (page != null) {
        _pages.add(page);
        _current = _pages.length - 1;
      }
    });
  }

  Future<void> _done() async {
    if (_busy || _pages.isEmpty) return;
    setState(() {
      _busy = true;
      _statusText = 'Exporting ${_pages.length} ${_pages.length == 1 ? 'page' : 'pages'}…';
    });
    try {
      final outputs = <Uint8List>[];
      for (final page in _pages) {
        final fullRes = await compute(
          _renderPageJob,
          _RenderJob(
            sourceBytes: page.originalBytes,
            quarterTurns: page.quarterTurns,
            quad: page.cropQuad,
            filter: page.filter,
            maxDimension: 2200,
            jpegQuality: 90,
          ),
        );
        outputs.add(fullRes ?? page.renderedPreviewBytes);
      }
      if (!mounted) return;
      Navigator.pop(context, outputs);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _statusText = null;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Export failed: $e')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(
          _pages.isEmpty
              ? 'Edit page'
              : 'Page ${_current + 1} / ${_pages.length}',
          overflow: TextOverflow.ellipsis,
        ),
        actions: [
          IconButton(
            onPressed: _busy || _pages.isEmpty ? null : _openCrop,
            icon: const Icon(Icons.crop),
            tooltip: 'Crop & straighten',
          ),
          IconButton(
            onPressed: _busy || _pages.isEmpty ? null : _rotate,
            icon: const Icon(Icons.rotate_right),
            tooltip: 'Rotate',
          ),
          if (_pages.length > 1)
            PopupMenuButton<String>(
              enabled: !_busy,
              tooltip: 'Page options',
              onSelected: (value) {
                switch (value) {
                  case 'prev':
                    _movePage(-1);
                  case 'next':
                    _movePage(1);
                  case 'delete':
                    _deletePage();
                }
              },
              itemBuilder: (context) => [
                PopupMenuItem(
                  value: 'prev',
                  enabled: _current > 0,
                  child: const ListTile(
                    leading: Icon(Icons.arrow_back),
                    title: Text('Move earlier'),
                    contentPadding: EdgeInsets.zero,
                  ),
                ),
                PopupMenuItem(
                  value: 'next',
                  enabled: _current < _pages.length - 1,
                  child: const ListTile(
                    leading: Icon(Icons.arrow_forward),
                    title: Text('Move later'),
                    contentPadding: EdgeInsets.zero,
                  ),
                ),
                const PopupMenuItem(
                  value: 'delete',
                  child: ListTile(
                    leading: Icon(Icons.delete_outline),
                    title: Text('Remove page'),
                    contentPadding: EdgeInsets.zero,
                  ),
                ),
              ],
            ),
        ],
      ),
      body: _pages.isEmpty
          ? const Center(child: CircularProgressIndicator())
          : LayoutBuilder(
              builder: (context, constraints) {
                final isCompactLandscape =
                    constraints.maxWidth > constraints.maxHeight &&
                    constraints.maxHeight < 520;
                final previewPane = Expanded(
                  child: Container(
                    color: Colors.black12,
                    padding: EdgeInsets.all(isCompactLandscape ? 8 : 12),
                    child: Stack(
                      alignment: Alignment.center,
                      children: [
                        Center(
                          child: _busy
                              ? Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    const CircularProgressIndicator(),
                                    if (_statusText != null) ...[
                                      const SizedBox(height: 12),
                                      Text(_statusText!),
                                    ],
                                  ],
                                )
                              : InteractiveViewer(
                                  child: Image.memory(
                                    _page.renderedPreviewBytes,
                                    fit: BoxFit.contain,
                                  ),
                                ),
                        ),
                        if (!_busy && _page.autoCropped)
                          Positioned(
                            top: 4,
                            child: ActionChip(
                              avatar: const Icon(Icons.crop, size: 16),
                              label: const Text('Auto-cropped · Tap to adjust'),
                              onPressed: _openCrop,
                            ),
                          ),
                      ],
                    ),
                  ),
                );

                final thumbnails = _pages.length > 1
                    ? SizedBox(
                        height: 68,
                        child: ListView.separated(
                          scrollDirection: Axis.horizontal,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 6,
                          ),
                          itemCount: _pages.length,
                          separatorBuilder: (_, _) => const SizedBox(width: 8),
                          itemBuilder: (context, i) => GestureDetector(
                            onTap: _busy
                                ? null
                                : () => setState(() => _current = i),
                            child: Container(
                              decoration: BoxDecoration(
                                border: Border.all(
                                  color: i == _current
                                      ? Theme.of(context).colorScheme.primary
                                      : Colors.transparent,
                                  width: 2,
                                ),
                              ),
                              child: Image.memory(
                                _pages[i].renderedPreviewBytes,
                                width: 42,
                                height: 54,
                                fit: BoxFit.cover,
                              ),
                            ),
                          ),
                        ),
                      )
                    : const SizedBox.shrink();

                final filterChips = isCompactLandscape
                    ? Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 8,
                        ),
                        child: Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: PageFilter.values
                              .map(
                                (f) => ChoiceChip(
                                  label: Text(f.label),
                                  selected: _page.filter == f,
                                  onSelected:
                                      _busy ? null : (_) => _applyFilter(f),
                                ),
                              )
                              .toList(),
                        ),
                      )
                    : SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 8,
                        ),
                        child: Row(
                          children: PageFilter.values
                              .map(
                                (f) => Padding(
                                  padding: const EdgeInsets.only(right: 8),
                                  child: ChoiceChip(
                                    label: Text(f.label),
                                    selected: _page.filter == f,
                                    onSelected:
                                        _busy ? null : (_) => _applyFilter(f),
                                  ),
                                ),
                              )
                              .toList(),
                        ),
                      );

                final actionRow = Padding(
                  padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                  child: Row(
                    children: [
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: _busy ? null : _addPage,
                          icon: const Icon(Icons.add_a_photo_outlined),
                          label: const Text(
                            'Add page',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: FilledButton.icon(
                          onPressed: _busy ? null : _done,
                          icon: const Icon(Icons.check),
                          label: const Text(
                            'Done',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ),
                    ],
                  ),
                );

                if (isCompactLandscape) {
                  return Row(
                    children: [
                      previewPane,
                      SafeArea(
                        left: false,
                        top: false,
                        child: SizedBox(
                          width: (constraints.maxWidth * 0.42).clamp(240.0, 340.0),
                          child: SingleChildScrollView(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                thumbnails,
                                filterChips,
                                const SizedBox(height: 8),
                                actionRow,
                              ],
                            ),
                          ),
                        ),
                      ),
                    ],
                  );
                }

                return Column(
                  children: [
                    previewPane,
                    Center(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 720),
                        child: SafeArea(
                          top: false,
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              thumbnails,
                              filterChips,
                              actionRow,
                            ],
                          ),
                        ),
                      ),
                    ),
                  ],
                );
              },
            ),
    );
  }
}

class _PreparedResult {
  final Uint8List originalBytes;
  final Uint8List previewBytes;
  final int previewWidth;
  final int previewHeight;
  final CropQuad initialQuad;
  final Uint8List renderedPreviewBytes;

  const _PreparedResult({
    required this.originalBytes,
    required this.previewBytes,
    required this.previewWidth,
    required this.previewHeight,
    required this.initialQuad,
    required this.renderedPreviewBytes,
  });
}

_PreparedResult? _prepareAndRenderJob(Uint8List rawBytes) {
  final prepared = ImageTools.preparePage(rawBytes);
  if (prepared == null) return null;
  final initialQuad = prepared.detectedQuad ?? CropQuad.full;
  final rendered = ImageTools.renderPage(
    prepared.previewBytes,
    quad: initialQuad,
    filter: PageFilter.blackAndWhite,
    jpegQuality: 85,
  );
  return _PreparedResult(
    originalBytes: prepared.originalBytes,
    previewBytes: prepared.previewBytes,
    previewWidth: prepared.previewWidth,
    previewHeight: prepared.previewHeight,
    initialQuad: initialQuad,
    renderedPreviewBytes: rendered ?? prepared.previewBytes,
  );
}

class _RenderJob {
  final Uint8List sourceBytes;
  final int quarterTurns;
  final CropQuad quad;
  final PageFilter filter;
  final int? maxDimension;
  final int jpegQuality;

  const _RenderJob({
    required this.sourceBytes,
    required this.quarterTurns,
    required this.quad,
    required this.filter,
    this.maxDimension,
    required this.jpegQuality,
  });
}

Uint8List? _renderPageJob(_RenderJob job) {
  return ImageTools.renderPage(
    job.sourceBytes,
    quarterTurns: job.quarterTurns,
    quad: job.quad,
    filter: job.filter,
    maxDimension: job.maxDimension,
    jpegQuality: job.jpegQuality,
  );
}
