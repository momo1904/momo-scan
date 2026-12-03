import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import 'image_tools.dart';

/// Interactive 4-corner perspective crop screen.
///
/// Displays [imageBytes] (already oriented) and lets the user drag the 4
/// document corners, run auto-detection, or reset to the full frame.
class CropScreen extends StatefulWidget {
  final Uint8List imageBytes;
  final int imageWidth;
  final int imageHeight;
  final CropQuad initialQuad;

  const CropScreen({
    super.key,
    required this.imageBytes,
    required this.imageWidth,
    required this.imageHeight,
    required this.initialQuad,
  });

  @override
  State<CropScreen> createState() => _CropScreenState();
}

class _CropScreenState extends State<CropScreen> {
  late List<QuadPoint> _corners;
  int? _activeCorner;
  bool _detecting = false;

  @override
  void initState() {
    super.initState();
    _corners = widget.initialQuad.corners;
  }

  Rect _computeImageRect(Size boxSize) {
    final imgW = math.max(1, widget.imageWidth).toDouble();
    final imgH = math.max(1, widget.imageHeight).toDouble();
    final imgAspect = imgW / imgH;
    final boxAspect = boxSize.width / math.max(1.0, boxSize.height);

    late final double drawW;
    late final double drawH;
    if (imgAspect > boxAspect) {
      drawW = boxSize.width;
      drawH = drawW / imgAspect;
    } else {
      drawH = boxSize.height;
      drawW = drawH * imgAspect;
    }
    final left = (boxSize.width - drawW) / 2.0;
    final top = (boxSize.height - drawH) / 2.0;
    return Rect.fromLTWH(left, top, drawW, drawH);
  }

  Offset _toScreen(QuadPoint p, Rect imageRect) {
    return Offset(
      imageRect.left + p.x * imageRect.width,
      imageRect.top + p.y * imageRect.height,
    );
  }

  void _onPanStart(DragStartDetails details, Rect imageRect) {
    final touch = details.localPosition;
    var bestIdx = -1;
    var bestDist = 48.0; // generous touch target radius in logical px
    for (var i = 0; i < 4; i++) {
      final pos = _toScreen(_corners[i], imageRect);
      final d = (pos - touch).distance;
      if (d < bestDist) {
        bestDist = d;
        bestIdx = i;
      }
    }
    if (bestIdx != -1) {
      setState(() => _activeCorner = bestIdx);
    }
  }

  void _onPanUpdate(DragUpdateDetails details, Rect imageRect) {
    final idx = _activeCorner;
    if (idx == null || imageRect.width <= 0 || imageRect.height <= 0) return;

    final current = _corners[idx];
    final nextX = (current.x + details.delta.dx / imageRect.width).clamp(0.0, 1.0);
    final nextY =
        (current.y + details.delta.dy / imageRect.height).clamp(0.0, 1.0);

    setState(() {
      _corners[idx] = QuadPoint(nextX, nextY);
    });
  }

  void _onPanEnd(DragEndDetails details) {
    if (_activeCorner != null) {
      setState(() => _activeCorner = null);
    }
  }

  Future<void> _autoDetect() async {
    setState(() => _detecting = true);
    final detected = await compute(_detectQuadJob, widget.imageBytes);
    if (!mounted) return;
    setState(() {
      _detecting = false;
      if (detected != null) {
        _corners = detected.corners;
      }
    });
    if (detected == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('No clear page edges detected — adjust corners manually.'),
        ),
      );
    }
  }

  void _resetFull() {
    setState(() {
      _corners = CropQuad.full.corners;
    });
  }

  void _apply() {
    Navigator.pop(
      context,
      CropQuad(
        topLeft: _corners[0].clamped(),
        topRight: _corners[1].clamped(),
        bottomRight: _corners[2].clamped(),
        bottomLeft: _corners[3].clamped(),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final accent = Theme.of(context).colorScheme.primary;
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        title: const Text('Adjust crop'),
      ),
      body: Column(
        children: [
          Expanded(
            child: LayoutBuilder(
              builder: (context, outerConstraints) {
                final pad = outerConstraints.maxHeight < 480 ? 12.0 : 20.0;
                return Padding(
                  padding: EdgeInsets.all(pad),
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      final boxSize = constraints.biggest;
                      final imageRect = _computeImageRect(boxSize);
                      return GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onPanStart: (d) => _onPanStart(d, imageRect),
                        onPanUpdate: (d) => _onPanUpdate(d, imageRect),
                        onPanEnd: _onPanEnd,
                        child: Stack(
                          children: [
                            Positioned.fromRect(
                              rect: imageRect,
                              child: Image.memory(
                                widget.imageBytes,
                                fit: BoxFit.fill,
                              ),
                            ),
                            Positioned.fill(
                              child: CustomPaint(
                                painter: _CropOverlayPainter(
                                  corners: _corners,
                                  imageRect: imageRect,
                                  activeCorner: _activeCorner,
                                  accentColor: accent,
                                ),
                              ),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
                );
              },
            ),
          ),
          SafeArea(
            top: false,
            child: Container(
              color: Theme.of(context).colorScheme.surface,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              child: Row(
                children: [
                  Flexible(
                    child: TextButton.icon(
                      onPressed: _detecting ? null : _autoDetect,
                      icon: _detecting
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.auto_fix_high),
                      label: const Text(
                        'Auto',
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ),
                  Flexible(
                    child: TextButton.icon(
                      onPressed: _detecting ? null : _resetFull,
                      icon: const Icon(Icons.crop_free),
                      label: const Text(
                        'Full',
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ),
                  const Spacer(),
                  FilledButton.icon(
                    onPressed: _detecting ? null : _apply,
                    icon: const Icon(Icons.check),
                    label: const Text('Apply'),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _CropOverlayPainter extends CustomPainter {
  final List<QuadPoint> corners;
  final Rect imageRect;
  final int? activeCorner;
  final Color accentColor;

  _CropOverlayPainter({
    required this.corners,
    required this.imageRect,
    required this.activeCorner,
    required this.accentColor,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final pts = corners
        .map(
          (p) => Offset(
            imageRect.left + p.x * imageRect.width,
            imageRect.top + p.y * imageRect.height,
          ),
        )
        .toList();

    // Dim area outside the crop quadrilateral.
    final maskPath = Path()
      ..fillType = PathFillType.evenOdd
      ..addRect(Offset.zero & size)
      ..addPolygon(pts, true);
    canvas.drawPath(maskPath, Paint()..color = Colors.black54);

    // Draw polygon border.
    final borderPaint = Paint()
      ..color = accentColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.5;
    final polyPath = Path()..addPolygon(pts, true);
    canvas.drawPath(polyPath, borderPaint);

    // Draw subtle alignment guides inside the quad while dragging.
    if (activeCorner != null) {
      final guidePaint = Paint()
        ..color = Colors.white38
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.0;
      for (final t in const [1 / 3, 2 / 3]) {
        final top = Offset.lerp(pts[0], pts[1], t)!;
        final bot = Offset.lerp(pts[3], pts[2], t)!;
        canvas.drawLine(top, bot, guidePaint);
        final left = Offset.lerp(pts[0], pts[3], t)!;
        final right = Offset.lerp(pts[1], pts[2], t)!;
        canvas.drawLine(left, right, guidePaint);
      }
    }

    // Draw draggable corner handles.
    for (var i = 0; i < 4; i++) {
      final isActive = i == activeCorner;
      final radius = isActive ? 18.0 : 12.0;

      if (isActive) {
        // Hollow crosshair ring so the user can see the corner under their finger.
        canvas.drawCircle(
          pts[i],
          radius,
          Paint()
            ..color = accentColor
            ..style = PaintingStyle.stroke
            ..strokeWidth = 3.0,
        );
        canvas.drawLine(
          pts[i] - const Offset(8, 0),
          pts[i] + const Offset(8, 0),
          Paint()
            ..color = Colors.white
            ..strokeWidth = 1.5,
        );
        canvas.drawLine(
          pts[i] - const Offset(0, 8),
          pts[i] + const Offset(0, 8),
          Paint()
            ..color = Colors.white
            ..strokeWidth = 1.5,
        );
      } else {
        canvas.drawCircle(
          pts[i],
          radius,
          Paint()..color = accentColor,
        );
        canvas.drawCircle(
          pts[i],
          radius,
          Paint()
            ..color = Colors.white
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2.5,
        );
      }
    }
  }

  @override
  bool shouldRepaint(covariant _CropOverlayPainter oldDelegate) => true;
}

CropQuad? _detectQuadJob(Uint8List bytes) =>
    ImageTools.detectDocumentQuad(bytes);
