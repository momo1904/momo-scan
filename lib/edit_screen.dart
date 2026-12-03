import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import 'camera_screen.dart';
import 'image_tools.dart';

/// One page being edited: raw bytes plus the currently selected filter.
class _WorkingPage {
  Uint8List bytes;
  PageFilter filter = PageFilter.original;

  _WorkingPage(this.bytes);
}

/// Edit screen for a document being scanned.
///
/// Shows the current page, lets the user rotate it and apply filters,
/// add more pages, and finish. On finish it pops with the list of
/// processed page images (JPEG bytes) ready to be saved as a document.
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

  @override
  void initState() {
    super.initState();
    _loadFirst();
  }

  Future<void> _loadFirst() async {
    final bytes = await widget.firstPage.readAsBytes();
    if (!mounted) return;
    setState(() => _pages.add(_WorkingPage(bytes)));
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

  Future<void> _applyFilter(PageFilter filter) async {
    setState(() => _busy = true);
    // Image processing can be slow; run it off the UI thread.
    final processed = await compute(
      _filterJob,
      _FilterJob(_page.bytes, filter),
    );
    if (!mounted) return;
    setState(() {
      if (processed != null) _page.bytes = processed;
      _page.filter = filter;
      _busy = false;
    });
  }

  Future<void> _rotate() async {
    setState(() => _busy = true);
    final processed = await compute(_rotateJob, _page.bytes);
    if (!mounted) return;
    setState(() {
      if (processed != null) _page.bytes = processed;
      _busy = false;
    });
  }

  Future<void> _addPage() async {
    final file = await Navigator.push<File>(
      context,
      MaterialPageRoute(builder: (_) => const CameraScreen()),
    );
    if (file == null || !mounted) return;
    final bytes = await file.readAsBytes();
    if (!mounted) return;
    setState(() {
      _pages.add(_WorkingPage(bytes));
      _current = _pages.length - 1;
    });
  }

  void _done() {
    Navigator.pop(context, _pages.map((p) => p.bytes).toList());
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(
          _pages.isEmpty
              ? 'Edit page'
              : 'Page ${_current + 1} of ${_pages.length}',
        ),
        actions: [
          IconButton(
            onPressed: _busy || _pages.isEmpty || _current == 0
                ? null
                : () => _movePage(-1),
            icon: const Icon(Icons.arrow_back),
            tooltip: 'Move page earlier',
          ),
          IconButton(
            onPressed: _busy || _pages.isEmpty || _current >= _pages.length - 1
                ? null
                : () => _movePage(1),
            icon: const Icon(Icons.arrow_forward),
            tooltip: 'Move page later',
          ),
          IconButton(
            onPressed: _busy || _pages.isEmpty ? null : _rotate,
            icon: const Icon(Icons.rotate_right),
            tooltip: 'Rotate',
          ),
        ],
      ),
      body: _pages.isEmpty
          ? const Center(child: CircularProgressIndicator())
          : Column(
              children: [
                Expanded(
                  child: Container(
                    color: Colors.black12,
                    padding: const EdgeInsets.all(12),
                    child: Center(
                      child: _busy
                          ? const CircularProgressIndicator()
                          : Image.memory(_page.bytes, fit: BoxFit.contain),
                    ),
                  ),
                ),
                if (_pages.length > 1)
                  SizedBox(
                    height: 72,
                    child: ListView.separated(
                      scrollDirection: Axis.horizontal,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 8,
                      ),
                      itemCount: _pages.length,
                      separatorBuilder: (_, _) => const SizedBox(width: 8),
                      itemBuilder: (context, i) => GestureDetector(
                        onTap: () => setState(() => _current = i),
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
                            _pages[i].bytes,
                            width: 44,
                            height: 56,
                            fit: BoxFit.cover,
                          ),
                        ),
                      ),
                    ),
                  ),
                SafeArea(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      SingleChildScrollView(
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
                                    onSelected: _busy
                                        ? null
                                        : (_) => _applyFilter(f),
                                  ),
                                ),
                              )
                              .toList(),
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                        child: Row(
                          children: [
                            Expanded(
                              child: OutlinedButton.icon(
                                onPressed: _busy ? null : _addPage,
                                icon: const Icon(Icons.add_a_photo_outlined),
                                label: const Text('Add page'),
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: FilledButton.icon(
                                onPressed: _busy ? null : _done,
                                icon: const Icon(Icons.check),
                                label: const Text('Done'),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
    );
  }
}

class _FilterJob {
  final Uint8List bytes;
  final PageFilter filter;
  const _FilterJob(this.bytes, this.filter);
}

Uint8List? _filterJob(_FilterJob job) =>
    ImageTools.applyFilter(job.bytes, job.filter);

Uint8List? _rotateJob(Uint8List bytes) => ImageTools.rotate90(bytes);
