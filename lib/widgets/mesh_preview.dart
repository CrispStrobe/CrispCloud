import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../l10n/mesh_preview_strings.dart';
import '../services/mesh_preview_worker.dart';
import '../services/mesh_rasterizer.dart';

/// Everything a picture depends on; equal values mean an identical picture.
typedef _Picture = ({
  double azimuth,
  double elevation,
  double zoom,
  Offset pan,
  bool wire,
  Size size,
  double pixelRatio,
  Color color,
});

/// Triangle preview drawn in software; no native CAD engine or WebView.
class MeshPreview extends StatefulWidget {
  const MeshPreview({super.key, required this.bytes, required this.filename});
  final Uint8List bytes;
  final String filename;
  @override
  State<MeshPreview> createState() => _MeshPreviewState();
}

class _MeshPreviewState extends State<MeshPreview> {
  static const _minZoom = .1, _maxZoom = 20.0;

  /// Samples of a finished picture: enough for four per pixel in a usual
  /// window, and bounded for phones and very large screens.
  static const _maxSamples = 8000000;
  static const _minDraftPixels = 200000.0;

  MeshPreviewWorker? _worker;
  Object? _error;
  int _loadToken = 0;

  double _azimuth = meshStartAzimuth, _elevation = meshStartElevation;
  double _zoom = 1, _gestureScale = 1;
  Offset _pan = Offset.zero;
  bool _wire = false;

  _Picture? _wanted, _shown;
  ui.Image? _image;
  bool _shownIsDraft = false, _drawing = false, _moving = false;
  Timer? _settle;

  /// Pixels of a picture while the view moves, adjusted to the measured speed.
  double _draftPixels = MeshPreviewWorker.runsInBackground ? 600000 : 250000;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant MeshPreview oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(widget.bytes, oldWidget.bytes) ||
        widget.filename != oldWidget.filename) {
      _load();
    }
  }

  @override
  void dispose() {
    _loadToken++;
    _unload();
    super.dispose();
  }

  void _unload() {
    _settle?.cancel();
    _worker?.dispose();
    _worker = null;
    _image?.dispose();
    _image = null;
    _wanted = _shown = null;
    _drawing = _moving = false;
    _error = null;
  }

  Future<void> _load() async {
    _unload();
    _resetView();
    final token = ++_loadToken;
    try {
      final worker = await MeshPreviewWorker.start(
        widget.bytes,
        widget.filename,
      );
      if (token != _loadToken) return worker.dispose();
      setState(() => _worker = worker);
    } catch (error) {
      if (token == _loadToken) setState(() => _error = error);
    }
  }

  void _resetView() {
    _azimuth = meshStartAzimuth;
    _elevation = meshStartElevation;
    _zoom = 1;
    _pan = Offset.zero;
  }

  void _fit() => setState(_resetView);

  /// Zooms so that the point under [focus], measured from the middle of the
  /// view, stays in place.
  void _zoomBy(double factor, [Offset focus = Offset.zero]) {
    final zoom = (_zoom * factor).clamp(_minZoom, _maxZoom);
    _pan = focus - (focus - _pan) * (zoom / _zoom);
    _zoom = zoom;
  }

  void _request(_Picture picture) {
    if (picture == _wanted) return;
    // The first picture is drawn in full; later ones follow the hand first.
    if (_wanted != null) {
      _moving = true;
      _settle?.cancel();
      _settle = Timer(const Duration(milliseconds: 120), () {
        _moving = false;
        _draw();
      });
    }
    _wanted = picture;
    _draw();
  }

  Future<void> _draw() async {
    final worker = _worker, picture = _wanted;
    if (_drawing || worker == null || picture == null) return;
    final draft = _moving;
    if (picture == _shown && (draft || !_shownIsDraft)) return;
    final size = picture.size;
    final pixels =
        size.width * size.height * picture.pixelRatio * picture.pixelRatio;
    final wantedPixels = draft ? math.min(pixels, _draftPixels) : pixels;
    final limited = math.min(wantedPixels, _maxSamples.toDouble());
    final ratio = picture.pixelRatio * math.sqrt(limited / pixels);
    final width = math.max(1, (size.width * ratio).round());
    final height = math.max(1, (size.height * ratio).round());
    final token = _loadToken;
    final watch = Stopwatch()..start();
    _drawing = true;
    try {
      final rgba = await worker.render(
        MeshFrameRequest(
          width: width,
          height: height,
          scale:
              worker.info.fitScale(size.width, size.height) *
              picture.zoom *
              ratio,
          azimuth: picture.azimuth,
          elevation: picture.elevation,
          offsetX: picture.pan.dx * ratio,
          offsetY: picture.pan.dy * ratio,
          smooth: !draft && width * height * 4 <= _maxSamples,
          wireframe: picture.wire,
          red: (picture.color.r * 255).round(),
          green: (picture.color.g * 255).round(),
          blue: (picture.color.b * 255).round(),
        ),
      );
      // Without showing the picture: that waits for the screen at any size.
      final milliseconds = watch.elapsedMicroseconds / 1000;
      final image = await _decodePixels(rgba, width, height);
      if (token != _loadToken) return image.dispose();
      setState(() {
        _image?.dispose();
        _image = image;
        _shown = picture;
        _shownIsDraft = draft;
      });
      if (draft) {
        // Aim at 20 ms of drawing, which still follows the hand.
        _draftPixels = (wantedPixels * (20 / milliseconds).clamp(.6, 1.3))
            .clamp(_minDraftPixels, _maxSamples.toDouble());
      }
    } catch (error) {
      if (token == _loadToken) setState(() => _error = error);
      return;
    } finally {
      if (token == _loadToken) _drawing = false;
    }
    unawaited(_draw());
  }

  static Future<ui.Image> _decodePixels(Uint8List rgba, int width, int height) {
    final done = Completer<ui.Image>();
    ui.decodeImageFromPixels(
      rgba,
      width,
      height,
      ui.PixelFormat.rgba8888,
      done.complete,
    );
    return done.future;
  }

  /// The theme's hue at a medium brightness, which leaves room for lighter and
  /// darker faces on a light as well as on a dark background.
  static Color _modelColor(ColorScheme colors) {
    final hsl = HSLColor.fromColor(colors.primary);
    return hsl
        .withSaturation(math.min(hsl.saturation, .45))
        .withLightness(.7)
        .toColor();
  }

  String _describe(BuildContext context, MeshInfo info) {
    final locale = Localizations.localeOf(context).toString();
    final longest = math.max(info.sizeX, math.max(info.sizeY, info.sizeZ));
    final length = NumberFormat(longest < 10 ? '#,##0.###' : '#,##0.#', locale);
    final size = [
      info.sizeX,
      info.sizeY,
      info.sizeZ,
    ].map(length.format).join(' × ');
    final count = NumberFormat.decimalPattern(locale)
        .format(info.triangleCount);
    return '${info.format} · $count ${meshPreviewText(context, 'triangles')}'
        ' · $size${info.unit == null ? '' : ' ${info.unit}'}';
  }

  @override
  Widget build(BuildContext context) {
    final error = _error;
    if (error != null) {
      final reason = error is FormatException
          ? meshPreviewText(context, error.message)
          : '$error';
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: SelectableText(
            '${meshPreviewText(context, '3D preview unavailable')}\n$reason',
          ),
        ),
      );
    }
    final info = _worker?.info;
    if (info == null) return const Center(child: CircularProgressIndicator());
    return LayoutBuilder(
      builder: (context, constraints) => Column(
        children: [
          ConstrainedBox(
            constraints: BoxConstraints(maxHeight: constraints.maxHeight * .4),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Wrap(
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(_describe(context, info)),
                      IconButton(
                        tooltip: meshPreviewText(context, 'Fit model'),
                        onPressed: _fit,
                        icon: const Icon(Icons.fit_screen),
                      ),
                      IconButton(
                        tooltip: meshPreviewText(context, 'Zoom in'),
                        onPressed: () => setState(() => _zoomBy(1.25)),
                        icon: const Icon(Icons.zoom_in),
                      ),
                      IconButton(
                        tooltip: meshPreviewText(context, 'Zoom out'),
                        onPressed: () => setState(() => _zoomBy(1 / 1.25)),
                        icon: const Icon(Icons.zoom_out),
                      ),
                      IconButton(
                        tooltip: meshPreviewText(context, 'Rotate left'),
                        onPressed: () => setState(() => _azimuth += .25),
                        icon: const Icon(Icons.rotate_left),
                      ),
                      IconButton(
                        tooltip: meshPreviewText(context, 'Rotate right'),
                        onPressed: () => setState(() => _azimuth -= .25),
                        icon: const Icon(Icons.rotate_right),
                      ),
                      IconButton(
                        tooltip: meshPreviewText(context, 'Wireframe'),
                        isSelected: _wire,
                        onPressed: () => setState(() => _wire = !_wire),
                        icon: const Icon(Icons.grid_3x3),
                      ),
                    ],
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 4,
                    ),
                    child: Text(
                      meshPreviewText(
                        context,
                        'Drag to rotate · scroll or pinch to zoom · geometry preview, without materials or textures',
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          Expanded(
            child: Semantics(
              label: '3D model. Drag to rotate; use the zoom and rotation buttons for alternative controls.',
              child: LayoutBuilder(
                builder: (context, constraints) =>
                    _surface(context, constraints.biggest),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _surface(BuildContext context, Size size) {
    if (size.isEmpty) return const SizedBox.shrink();
    _request((
      azimuth: _azimuth,
      elevation: _elevation,
      zoom: _zoom,
      pan: _pan,
      wire: _wire,
      size: size,
      pixelRatio: MediaQuery.devicePixelRatioOf(context),
      color: _modelColor(Theme.of(context).colorScheme),
    ));
    final image = _image;
    if (image == null) return const Center(child: CircularProgressIndicator());
    final middle = size.center(Offset.zero);
    return Listener(
      onPointerSignal: (event) {
        if (event is PointerScrollEvent) {
          setState(
            () => _zoomBy(
              math.exp(-event.scrollDelta.dy * .002),
              event.localPosition - middle,
            ),
          );
        }
      },
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        // The same wheel movement on a mouse and on a trackpad zooms.
        trackpadScrollCausesScale: true,
        onScaleStart: (_) => _gestureScale = 1,
        onScaleUpdate: (details) => setState(() {
          if (details.pointerCount > 1) {
            // Two fingers hold the model: it moves and grows with them.
            _pan += details.focalPointDelta;
          } else {
            // The touched side follows the hand. The view stops straight above
            // and straight below, so the model never turns upside down.
            _azimuth -= details.focalPointDelta.dx * .01;
            _elevation = (_elevation + details.focalPointDelta.dy * .01).clamp(
              -math.pi / 2,
              math.pi / 2,
            );
          }
          _zoomBy(
            details.scale / _gestureScale,
            details.localFocalPoint - middle,
          );
          _gestureScale = details.scale;
        }),
        onDoubleTap: _fit,
        child: RepaintBoundary(
          key: const ValueKey('mesh-surface'),
          child: RawImage(
            image: image,
            width: size.width,
            height: size.height,
            fit: BoxFit.fill,
            filterQuality: FilterQuality.medium,
          ),
        ),
      ),
    );
  }
}
