import 'dart:async';
import 'dart:io';

import 'package:camera/camera.dart';
import 'package:image_picker/image_picker.dart';
import 'package:material_ui/material_ui.dart';

/// Camera capture screen. Returns the captured image [File] via Navigator.pop,
/// or null if the user backs out.
class CameraScreen extends StatefulWidget {
  const CameraScreen({super.key});

  @override
  State<CameraScreen> createState() => _CameraScreenState();
}

class _CameraScreenState extends State<CameraScreen> {
  // Keep chosen flash mode across multi-page captures in the same session.
  static FlashMode _savedFlashMode = FlashMode.off;

  CameraController? _controller;
  bool _ready = false;
  bool _busy = false;
  bool _flashSupported = true;
  FlashMode _flashMode = _savedFlashMode;
  Offset? _focusRingPosition;
  Timer? _focusTimer;
  String? _error;

  @override
  void initState() {
    super.initState();
    _initCamera();
  }

  Future<void> _initCamera() async {
    try {
      final cameras = await availableCameras();
      if (cameras.isEmpty) {
        setState(() => _error = 'No camera found on this device.');
        return;
      }
      final controller = CameraController(
        cameras.first,
        ResolutionPreset.high,
        enableAudio: false,
      );
      await controller.initialize();
      var flashOk = true;
      try {
        await controller.setFlashMode(_flashMode);
      } on CameraException {
        flashOk = false;
        _flashMode = FlashMode.off;
      }
      if (!mounted) {
        await controller.dispose();
        return;
      }
      setState(() {
        _controller = controller;
        _flashSupported = flashOk;
        _ready = true;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = 'Could not start the camera: $e');
    }
  }

  @override
  void dispose() {
    _focusTimer?.cancel();
    _controller?.dispose();
    super.dispose();
  }

  Future<void> _cycleFlash() async {
    final controller = _controller;
    if (controller == null || !_flashSupported || _busy) return;

    const order = [
      FlashMode.off,
      FlashMode.auto,
      FlashMode.always,
      FlashMode.torch,
    ];
    final next = order[(order.indexOf(_flashMode) + 1) % order.length];
    try {
      await controller.setFlashMode(next);
      _savedFlashMode = next;
      if (!mounted) return;
      setState(() => _flashMode = next);
    } on CameraException catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Flash unavailable: ${e.description ?? e.code}')),
      );
    }
  }

  Future<void> _onPreviewTap(
    TapDownDetails details,
    BuildContext previewContext,
  ) async {
    final controller = _controller;
    if (controller == null || !controller.value.isInitialized || _busy) return;
    final box = previewContext.findRenderObject() as RenderBox?;
    if (box == null || box.size.width <= 0 || box.size.height <= 0) return;

    final local = details.localPosition;
    final normalized = Offset(
      (local.dx / box.size.width).clamp(0.0, 1.0),
      (local.dy / box.size.height).clamp(0.0, 1.0),
    );

    _focusTimer?.cancel();
    setState(() => _focusRingPosition = local);
    _focusTimer = Timer(const Duration(milliseconds: 900), () {
      if (mounted) setState(() => _focusRingPosition = null);
    });

    try {
      await controller.setFocusPoint(normalized);
      await controller.setExposurePoint(normalized);
    } on CameraException {
      // Some devices/lenses don't support manual focus or exposure points.
    }
  }

  Future<void> _capture() async {
    final controller = _controller;
    if (controller == null || _busy) return;
    setState(() => _busy = true);
    try {
      final shot = await controller.takePicture();
      if (!mounted) return;
      Navigator.pop(context, File(shot.path));
    } catch (e) {
      if (!mounted) return;
      setState(() => _busy = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Capture failed: $e')),
      );
    }
  }

  Future<void> _pickFromGallery() async {
    final picker = ImagePicker();
    final picked = await picker.pickImage(source: ImageSource.gallery);
    if (picked == null || !mounted) return;
    Navigator.pop(context, File(picked.path));
  }

  IconData _flashIcon(FlashMode mode) {
    switch (mode) {
      case FlashMode.off:
        return Icons.flash_off;
      case FlashMode.auto:
        return Icons.flash_auto;
      case FlashMode.always:
        return Icons.flash_on;
      case FlashMode.torch:
        return Icons.flashlight_on;
    }
  }

  String _flashLabel(FlashMode mode) {
    switch (mode) {
      case FlashMode.off:
        return 'Off';
      case FlashMode.auto:
        return 'Auto';
      case FlashMode.always:
        return 'On';
      case FlashMode.torch:
        return 'Torch';
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Scan page'),
        actions: [
          if (_ready && _flashSupported)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: TextButton.icon(
                onPressed: _busy ? null : _cycleFlash,
                icon: Icon(_flashIcon(_flashMode)),
                label: Text(_flashLabel(_flashMode)),
              ),
            ),
        ],
      ),
      body: _buildBody(),
    );
  }

  Widget _buildBody() {
    if (_error != null) {
      return Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.no_photography_outlined, size: 56),
              const SizedBox(height: 16),
              Text(_error!, textAlign: TextAlign.center),
              const SizedBox(height: 24),
              FilledButton.icon(
                onPressed: _pickFromGallery,
                icon: const Icon(Icons.photo_library_outlined),
                label: const Text('Pick from gallery'),
              ),
            ],
          ),
        ),
      );
    }
    if (!_ready || _controller == null) {
      return const Center(child: CircularProgressIndicator());
    }

    final preview = Expanded(
      child: Center(
        child: Builder(
          builder: (previewContext) => GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapDown: (details) => _onPreviewTap(details, previewContext),
            child: Stack(
              alignment: Alignment.center,
              children: [
                CameraPreview(_controller!),
                if (_focusRingPosition != null)
                  Positioned(
                    left: _focusRingPosition!.dx - 28,
                    top: _focusRingPosition!.dy - 28,
                    child: IgnorePointer(
                      child: Container(
                        width: 56,
                        height: 56,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: Colors.amberAccent,
                            width: 2,
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );

    final galleryBtn = IconButton(
      onPressed: _busy ? null : _pickFromGallery,
      icon: const Icon(Icons.photo_library_outlined, size: 30),
      tooltip: 'Pick from gallery',
    );
    final shutterBtn = FilledButton(
      onPressed: _busy ? null : _capture,
      style: FilledButton.styleFrom(
        shape: const CircleBorder(),
        padding: const EdgeInsets.all(20),
      ),
      child: _busy
          ? const SizedBox(
              width: 28,
              height: 28,
              child: CircularProgressIndicator(
                color: Colors.white,
                strokeWidth: 3,
              ),
            )
          : const Icon(Icons.camera_alt, size: 28),
    );
    final flashBtn = IconButton(
      onPressed: (!_flashSupported || _busy) ? null : _cycleFlash,
      icon: Icon(
        _flashSupported ? _flashIcon(_flashMode) : Icons.flash_off,
        size: 28,
      ),
      tooltip: _flashSupported
          ? 'Flash: ${_flashLabel(_flashMode)}'
          : 'Flash not available',
    );

    return LayoutBuilder(
      builder: (context, constraints) {
        final isCompactLandscape =
            constraints.maxWidth > constraints.maxHeight &&
            constraints.maxHeight < 520;
        if (isCompactLandscape) {
          return Row(
            children: [
              preview,
              SafeArea(
                left: false,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                    children: [flashBtn, shutterBtn, galleryBtn],
                  ),
                ),
              ),
            ],
          );
        }
        return Column(
          children: [
            preview,
            SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 16),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                  children: [galleryBtn, shutterBtn, flashBtn],
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}
