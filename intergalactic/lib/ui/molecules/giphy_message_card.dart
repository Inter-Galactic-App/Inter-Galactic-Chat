import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart'
    show RenderAbstractViewport, RenderImage;
import 'package:intergalactic/client/components/gif/giphy_message.dart';
import 'package:intergalactic/client/components/gif/giphy_v1_client.dart';
import 'package:intergalactic/client/components/gif/klipy_media_loader.dart';
import 'package:intergalactic/ui/accessibility/accessibility_scope.dart';
import 'package:intergalactic/ui/accessibility/accessible_interactive_region.dart';
import 'package:intergalactic/ui/atoms/lightbox.dart';
import 'package:url_launcher/url_launcher.dart';

typedef GiphyResolve =
    Future<GiphyResult?> Function(
      GiphyMessage message, {
      required bool manualConsent,
    });

/// The account owner supplies resolution, transport and revocation authority.
/// No key/provider selection or default network implementation lives here.
class GiphyMessageCard extends StatefulWidget {
  const GiphyMessageCard({
    super.key,
    required this.message,
    required this.resolve,
    required this.fetch,
    required this.isCurrent,
    this.autoLoad = false,
    this.onSetup,
    this.onSelected,
    this.clientId,
    this.binding,
    this.changes,
    this.loader,
    this.previewOnly = false,
    this.scopedFetch,
  });

  final GiphyMessage message;
  final GiphyResolve resolve;
  final Future<Uint8List> Function(String) fetch;
  final bool Function() isCurrent;
  final bool autoLoad;
  final VoidCallback? onSetup;
  final VoidCallback? onSelected;
  final String? clientId;

  /// Stable account/session/source/consent identity, independent of closures.
  final Object? binding;
  final Listenable? changes;
  final KlipyMediaLoader? loader;
  final bool previewOnly;
  final Future<Uint8List> Function(String, bool Function())? scopedFetch;

  @override
  State<GiphyMessageCard> createState() => _GiphyMessageCardState();
}

class _GiphyMessageCardState extends State<GiphyMessageCard> {
  late KlipyMediaLoader _loader;
  final _imageKey = GlobalKey();
  final _focusedImageKey = GlobalKey();
  final _decoding = <ui.Codec>{};
  ui.Codec? _codec;
  ui.Image? _frame;
  GiphyResult? _result;
  Timer? _timer;
  ScrollPosition? _scrollPosition;
  StreamController<void>? _focusedUpdates;
  var _generation = 0;
  var _loading = false;
  var _failed = false;
  var _setupRequired = false;
  var _manualConsent = false;
  var _paused = false;
  var _seen = false;
  var _visibilityQueued = false;
  static var _intentSequence = 0;

  bool get _current {
    try {
      return mounted && widget.isCurrent();
    } catch (_) {
      return false;
    }
  }

  bool _operationCurrent(int generation) =>
      _current &&
      generation == _generation &&
      (_manualConsent || widget.autoLoad);

  String _intent() => 'giphy-ui-${_intentSequence++}';

  @override
  void initState() {
    super.initState();
    _loader = widget.loader ?? KlipyMediaLoader();
    widget.changes?.addListener(_onChanges);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final position = Scrollable.maybeOf(context)?.position;
    if (position != _scrollPosition) {
      _scrollPosition?.removeListener(_scheduleVisibilityCheck);
      _scrollPosition = position;
      _scrollPosition?.addListener(_scheduleVisibilityCheck);
    }
    final wasPaused = _paused;
    _paused =
        AccessibilityScope.of(context).pauseAnimatedMedia ||
        MediaQuery.disableAnimationsOf(context) ||
        (!TickerMode.valuesOf(context).enabled && _focusedUpdates == null);
    if (_paused) {
      _timer?.cancel();
    } else if (wasPaused && !_decoding.contains(_codec)) {
      _schedule(const Duration(milliseconds: 20), _generation);
    }
    _scheduleVisibilityCheck();
  }

  @override
  void didUpdateWidget(covariant GiphyMessageCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.changes != widget.changes) {
      oldWidget.changes?.removeListener(_onChanges);
      widget.changes?.addListener(_onChanges);
    }
    final stableBinding =
        widget.binding != null && widget.binding == oldWidget.binding;
    if (widget.key == null ||
        !oldWidget.message.hasSameContentAs(widget.message) ||
        oldWidget.binding != widget.binding ||
        oldWidget.clientId != widget.clientId ||
        oldWidget.loader != widget.loader ||
        oldWidget.autoLoad != widget.autoLoad ||
        oldWidget.previewOnly != widget.previewOnly ||
        (oldWidget.onSelected == null) != (widget.onSelected == null) ||
        (!stableBinding &&
            (oldWidget.resolve != widget.resolve ||
                oldWidget.fetch != widget.fetch ||
                oldWidget.isCurrent != widget.isCurrent)) ||
        !_current) {
      _clear();
      _loading = false;
      _failed = false;
      _setupRequired = false;
      _loader = widget.loader ?? KlipyMediaLoader();
    }
    _scheduleVisibilityCheck();
  }

  void _onChanges() {
    if (!mounted) return;
    if (!_current) {
      _clear();
      _loading = false;
    } else if (_setupRequired) {
      _setupRequired = false;
    }
    setState(() {});
    _scheduleVisibilityCheck();
  }

  void _clear() {
    _generation++;
    _manualConsent = false;
    _seen = false;
    _result = null;
    _timer?.cancel();
    final codec = _codec;
    _codec = null;
    if (codec != null && !_decoding.contains(codec)) codec.dispose();
    _frame?.dispose();
    _frame = null;
    _focusedUpdates?.add(null);
  }

  Future<void> _load({required bool manualConsent}) async {
    if (_loading || !_current || (!manualConsent && !widget.autoLoad)) return;
    _clear();
    _manualConsent = manualConsent;
    final generation = _generation;
    final message = widget.message;
    final resolve = widget.resolve;
    final fetch = widget.fetch;
    _loading = true;
    _failed = false;
    _setupRequired = false;
    setState(() {});
    try {
      final result = await resolve(message, manualConsent: manualConsent);
      if (!_operationCurrent(generation)) return;
      if (result == null) {
        _setupRequired = true;
        return;
      }
      if (result.message.id != message.id ||
          result.message.canonicalLink != message.canonicalLink) {
        throw const GiphyRefusal('selection-mismatch');
      }
      final scoped = widget.scopedFetch;
      final playback = await _loader.loadGiphy(
        widget.previewOnly ? result.preview : result.media,
        fetch: scoped == null
            ? fetch
            : (uri) => scoped(uri, () => _operationCurrent(generation)),
        isCurrent: () => _operationCurrent(generation),
      );
      if (!_operationCurrent(generation)) {
        playback.firstFrame.image.dispose();
        playback.codec.dispose();
        return;
      }
      _result = result;
      _codec = playback.codec;
      _frame = playback.firstFrame.image;
      _schedule(playback.firstFrame.duration, generation);
      _scheduleVisibilityCheck();
    } catch (_) {
      if (_operationCurrent(generation)) _failed = true;
    } finally {
      if (mounted && generation == _generation) {
        _loading = false;
        setState(() {});
        _scheduleVisibilityCheck();
      }
    }
  }

  void _schedule(Duration delay, int generation) {
    if (!_operationCurrent(generation) ||
        _paused ||
        _codec == null ||
        _codec!.frameCount <= 1)
      return;
    final codec = _codec!;
    _timer = Timer(
      delay > Duration.zero ? delay : const Duration(milliseconds: 20),
      () async {
        if (!_operationCurrent(generation) || _paused) return;
        _decoding.add(codec);
        try {
          final frame = await codec.getNextFrame();
          if (!_operationCurrent(generation) || _paused) {
            frame.image.dispose();
            return;
          }
          final old = _frame;
          _frame = frame.image;
          old?.dispose();
          setState(() {});
          _focusedUpdates?.add(null);
          _scheduleVisibilityCheck();
          _schedule(frame.duration, generation);
        } catch (_) {
          if (mounted && generation == _generation) {
            _clear();
            _failed = true;
            setState(() {});
          }
        } finally {
          _decoding.remove(codec);
          if (_codec != codec) codec.dispose();
        }
      },
    );
  }

  // Same scroll/viewport mechanism as InboxMessagePreview, applied to the
  // painted asset rather than merely a mounted card or completed download.
  bool _visible(BuildContext targetContext) {
    final object = targetContext.findRenderObject();
    if (object is! RenderBox ||
        !object.attached ||
        !object.hasSize ||
        object.size.isEmpty ||
        !TickerMode.valuesOf(targetContext).enabled ||
        ModalRoute.of(targetContext)?.isCurrent == false)
      return false;
    var visible = true;
    targetContext.visitAncestorElements((element) {
      final ancestor = element.widget;
      if ((ancestor is Offstage && ancestor.offstage) ||
          (ancestor is Visibility && !ancestor.visible) ||
          (ancestor is Opacity && ancestor.opacity == 0))
        visible = false;
      return visible;
    });
    if (!visible) return false;
    var rect = Offset.zero & object.size;
    if (object is RenderImage && object.image != null) {
      final image = object.image!;
      final fitted = applyBoxFit(
        BoxFit.contain,
        Size(image.width.toDouble(), image.height.toDouble()),
        object.size,
      );
      rect = Alignment.center.inscribe(fitted.destination, rect);
    }
    final global = Rect.fromPoints(
      object.localToGlobal(rect.topLeft),
      object.localToGlobal(rect.bottomRight),
    );
    if (!global.overlaps(Offset.zero & MediaQuery.sizeOf(targetContext)))
      return false;
    final viewport = RenderAbstractViewport.maybeOf(object);
    final position = Scrollable.maybeOf(targetContext)?.position;
    if (viewport == null || position == null) return true;
    final start = viewport.getOffsetToReveal(object, 0, rect: rect).offset;
    final extent = position.axis == Axis.vertical ? rect.height : rect.width;
    return start < position.pixels + position.viewportDimension &&
        start + extent > position.pixels;
  }

  void _scheduleVisibilityCheck() {
    if (!mounted || _visibilityQueued) return;
    _visibilityQueued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _visibilityQueued = false;
      if (!_current) {
        if (_frame != null || _loading) {
          _clear();
          _loading = false;
          if (mounted) setState(() {});
        }
        return;
      }
      if (_frame == null) {
        if (widget.autoLoad &&
            !_loading &&
            !_failed &&
            !_setupRequired &&
            _visible(context)) {
          unawaited(_load(manualConsent: false));
        }
        return;
      }
      final displayContext =
          _focusedImageKey.currentContext ?? _imageKey.currentContext;
      if (!_seen && displayContext != null && _visible(displayContext)) {
        _seen = true;
        final result = _result;
        if (result != null)
          unawaited(result.actions.seen(_intent()).catchError((Object _) {}));
      }
    });
  }

  void _clicked() {
    if (!_operationCurrent(_generation)) return;
    final result = _result;
    if (result != null)
      unawaited(result.actions.clicked(_intent()).catchError((Object _) {}));
  }

  Future<void> _activateGif() async {
    final generation = _generation;
    if (!_operationCurrent(generation) || _frame == null) return;
    final onSelected = widget.onSelected;
    if (onSelected == null) {
      await _openFocusedView();
      return;
    }
    _clicked();
    if (_operationCurrent(generation) && _frame != null) onSelected();
  }

  Future<void> _openFocusedView() async {
    if (!_operationCurrent(_generation) ||
        _frame == null ||
        _focusedUpdates != null)
      return;
    final generation = _generation;
    final media = _result!.media;
    _clicked();
    if (!_operationCurrent(generation) || _frame == null) return;
    final updates = StreamController<void>.broadcast();
    _focusedUpdates = updates;
    try {
      await Lightbox.show(
        context,
        aspectRatio: media.width / media.height,
        customWidget: StreamBuilder<void>(
          stream: updates.stream,
          builder: (context, _) {
            _scheduleVisibilityCheck();
            return Material(
              type: MaterialType.transparency,
              child: _operationCurrent(generation) && _frame != null
                  ? Semantics(
                      image: true,
                      label:
                          widget.message.description ??
                          widget.message.title ??
                          'GIPHY GIF',
                      child: RawImage(
                        key: _focusedImageKey,
                        image: _frame,
                        fit: BoxFit.contain,
                      ),
                    )
                  : const Center(child: Text('GIF playback unavailable')),
            );
          },
        ),
        actionsBuilder: (context) => IconButton(
          tooltip: 'Close',
          icon: const Icon(Icons.close),
          onPressed: () => Navigator.of(context).pop(),
        ),
        mobileActionsBuilder: (context, dismiss) => IconButton(
          tooltip: 'Close',
          icon: const Icon(Icons.close),
          onPressed: dismiss,
        ),
      );
    } finally {
      _focusedUpdates = null;
      await updates.close();
      _scheduleVisibilityCheck();
    }
  }

  Future<void> _openLink() async {
    if (!_current) return;
    _clicked();
    if (!_current) return;
    try {
      await launchUrl(
        Uri.parse(widget.message.canonicalLink),
        mode: LaunchMode.externalApplication,
      );
    } catch (_) {
      // The selectable canonical link remains usable without plugin support.
    }
  }

  @override
  void dispose() {
    widget.changes?.removeListener(_onChanges);
    _scrollPosition?.removeListener(_scheduleVisibilityCheck);
    _clear();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    _scheduleVisibilityCheck();
    final frame = _current ? _frame : null;
    final media = _result?.media;
    if (widget.previewOnly) {
      final preview = _result?.preview;
      return AspectRatio(
        aspectRatio: preview == null ? 1 : preview.width / preview.height,
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (frame != null)
              AccessibleInteractiveRegion(
                semanticLabel: 'Select GIF',
                onActivate: _activateGif,
                child: Semantics(
                  image: true,
                  label:
                      widget.message.description ??
                      widget.message.title ??
                      'GIPHY GIF',
                  child: RawImage(
                    key: _imageKey,
                    image: frame,
                    fit: BoxFit.contain,
                  ),
                ),
              )
            else
              Center(
                child: _loading
                    ? const SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(),
                      )
                    : const Text('GIF preview unavailable', maxLines: 2),
              ),
            Positioned(
              left: 4,
              right: 4,
              bottom: 4,
              child: Text(
                'Powered By GIPHY',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.labelSmall,
              ),
            ),
          ],
        ),
      );
    }
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 320),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('Powered By GIPHY'),
          if (widget.message.title?.isNotEmpty == true)
            Text(
              widget.message.title!,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
            ),
          SelectableText(widget.message.canonicalLink),
          TextButton(
            onPressed: _current ? _openLink : null,
            child: const Text('Open GIPHY link'),
          ),
          if (frame != null && media != null)
            AccessibleInteractiveRegion(
              semanticLabel: widget.onSelected == null
                  ? 'Open GIF in focused view'
                  : 'Select GIF',
              onActivate: _activateGif,
              child: Semantics(
                image: true,
                label:
                    widget.message.description ??
                    widget.message.title ??
                    'GIPHY GIF',
                child: SizedBox(
                  width: 320,
                  height: (320 * media.height / media.width).clamp(40.0, 320.0),
                  child: RawImage(
                    key: _imageKey,
                    image: frame,
                    fit: BoxFit.contain,
                  ),
                ),
              ),
            ),
          if (_loading) const Text('Loading GIF from GIPHY.'),
          if (_setupRequired) ...[
            const Text(
              'Set up GIPHY to play this GIF here. The link remains available.',
            ),
            if (widget.onSetup != null)
              TextButton(
                onPressed: _current ? widget.onSetup : null,
                child: const Text('Set up GIPHY'),
              ),
          ],
          if (_failed)
            const Text(
              'GIPHY playback is unavailable. The link remains available.',
            ),
          if (frame == null && !_loading && _current)
            TextButton(
              onPressed: () => _load(manualConsent: true),
              child: Text(
                _failed ? 'Retry GIPHY playback' : 'Load once from GIPHY',
              ),
            ),
          if (frame == null)
            const Text(
              'Loading contacts GIPHY for media and may perform a fresh GIF lookup. '
              'GIPHY receives your network address, viewing time and a random account/provider '
              'identifier for view and click reporting. Room encryption does not hide these requests.',
            ),
        ],
      ),
    );
  }
}
