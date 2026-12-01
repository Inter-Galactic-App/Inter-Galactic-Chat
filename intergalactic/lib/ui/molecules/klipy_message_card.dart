import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intergalactic/client/components/gif/klipy_media_loader.dart';
import 'package:intergalactic/client/components/gif/klipy_message.dart';
import 'package:intergalactic/ui/accessibility/accessibility_scope.dart';
import 'package:intergalactic/config/app_globals.dart';
import 'package:intergalactic/config/preferences/preference.dart';
import 'package:intergalactic/ui/atoms/rich_text/spans/link.dart';
import 'package:intergalactic/ui/atoms/lightbox.dart';
import 'package:intergalactic/ui/accessibility/accessible_interactive_region.dart';
import 'package:intergalactic/ui/navigation/adaptive_dialog.dart';
import 'package:url_launcher/url_launcher.dart';

class KlipyMessageCard extends StatefulWidget {
  final KlipyMessage? message;
  final KlipyMediaLoader? loader;
  final bool autoLoad;
  final bool timeline;
  final String? clientId;
  final Future<Uint8List> Function(String)? fetch;
  final Future<Uint8List> Function(String, bool Function())? scopedFetch;
  final bool Function()? isCurrent;
  final Listenable? changes;
  final bool Function()? isAutoplayAllowed;
  final bool allowManualLoad;
  const KlipyMessageCard({
    super.key,
    this.message,
    this.loader,
    this.autoLoad = false,
    this.timeline = false,
    this.clientId,
    this.fetch,
    this.scopedFetch,
    this.isCurrent,
    this.changes,
    this.isAutoplayAllowed,
    this.allowManualLoad = false,
  });
  @override
  State<KlipyMessageCard> createState() => _KlipyMessageCardState();
}

class _KlipyMessageCardState extends State<KlipyMessageCard> {
  late KlipyMediaLoader _loader;
  ui.Codec? _codec;
  ui.Image? _frame;
  Timer? _timer;
  int _generation = 0;
  bool _loading = false, _failed = false, _paused = false;
  final Set<ui.Codec> _decodingCodecs = {};
  StreamSubscription<bool>? _consentSubscription;
  StreamSubscription<int>? _storeSubscription;
  int _storeEpoch = 0;
  bool _consent = false;
  bool _oneItemConsent = false;
  StreamController<void>? _focusedUpdates;

  bool get _timelineAllowed =>
      widget.key != null &&
      _storeEpoch == Preference.storeIncarnation &&
      (_oneItemConsent ||
          (_consent &&
              preferences.gifPlaybackEnabled.value &&
              (widget.isAutoplayAllowed?.call() ?? true)));
  bool get _valid =>
      (widget.isCurrent?.call() ?? true) &&
      (!widget.timeline || _timelineAllowed);
  bool get _autoLoad =>
      widget.timeline ? !_oneItemConsent && _timelineAllowed : widget.autoLoad;

  void _subscribeConsent() {
    _storeEpoch = Preference.storeIncarnation;
    _consent = preferences.gifPlaybackEnabled.value;
    if (widget.timeline) {
      _storeSubscription = Preference.onStoreChanged.listen((_) {
        if (!mounted) return;
        _consent = false;
        _oneItemConsent = false;
        _clear();
        _loading = false;
        setState(() {});
      });
      _consentSubscription = preferences.gifPlaybackEnabled.onChanged.listen((
        value,
      ) {
        if (!mounted) return;
        if (!value || _storeEpoch != Preference.storeIncarnation) {
          _consent = false;
          _oneItemConsent = false;
          _clear();
          _loading = false;
        } else {
          _consent = true;
          if (_frame == null && !_loading) unawaited(_load());
        }
        setState(() {});
      });
    }
  }

  @override
  void initState() {
    super.initState();
    _loader = widget.loader ?? KlipyMediaLoader(fetch: widget.fetch);
    widget.changes?.addListener(_sourceChanged);
    _subscribeConsent();
    if (_autoLoad) unawaited(_load());
  }

  void _sourceChanged() {
    if (!mounted) return;
    _oneItemConsent = false;
    _clear();
    _loading = false;
    if (_autoLoad && _valid) unawaited(_load());
    setState(() {});
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final wasPaused = _paused;
    _paused =
        AccessibilityScope.of(context).pauseAnimatedMedia ||
        MediaQuery.disableAnimationsOf(context);
    if (_paused) {
      _timer?.cancel();
    } else if (wasPaused && !_decodingCodecs.contains(_codec)) {
      _schedule(const Duration(milliseconds: 20), _generation);
    }
  }

  @override
  void didUpdateWidget(covariant KlipyMessageCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.changes != widget.changes) {
      oldWidget.changes?.removeListener(_sourceChanged);
      widget.changes?.addListener(_sourceChanged);
    }
    final sameContent =
        oldWidget.message != null &&
        widget.message != null &&
        oldWidget.message!.hasSameContentAs(widget.message!);
    if (widget.key == null ||
        !sameContent ||
        oldWidget.loader != widget.loader ||
        oldWidget.fetch != widget.fetch ||
        oldWidget.changes != widget.changes ||
        oldWidget.autoLoad != widget.autoLoad ||
        oldWidget.timeline != widget.timeline ||
        oldWidget.clientId != widget.clientId ||
        (widget.timeline && !_timelineAllowed)) {
      _clear();
      _oneItemConsent = false;
      _loader = widget.loader ?? KlipyMediaLoader(fetch: widget.fetch);
      _failed = false;
      _loading = false;
      if (oldWidget.timeline != widget.timeline) {
        unawaited(_consentSubscription?.cancel());
        unawaited(_storeSubscription?.cancel());
        _consentSubscription = null;
        _storeSubscription = null;
        _subscribeConsent();
      }
      if (_autoLoad) unawaited(_load());
    }
  }

  void _clear() {
    _generation++;
    _focusedUpdates?.add(null);
    _timer?.cancel();
    final codec = _codec;
    if (codec != null && !_decodingCodecs.contains(codec)) codec.dispose();
    _codec = null;
    _frame?.dispose();
    _frame = null;
  }

  Future<void> _load() async {
    final message = widget.message;
    if (message == null || _loading || !_loader.supported || !_valid) return;
    final generation = _generation;
    _loading = true;
    _failed = false;
    if (mounted) setState(() {});
    try {
      bool current() => mounted && generation == _generation && _valid;
      final scoped = widget.scopedFetch;
      final loader = scoped != null && widget.loader == null
          ? KlipyMediaLoader(fetch: (uri) => scoped(uri, current))
          : _loader;
      final playback = await loader.load(message, isCurrent: current);
      if (!mounted || generation != _generation || !_valid) {
        playback.firstFrame.image.dispose();
        playback.codec.dispose();
        return;
      }
      _codec = playback.codec;
      _frame = playback.firstFrame.image;
      _focusedUpdates?.add(null);
      _schedule(playback.firstFrame.duration, generation);
    } catch (_) {
      if (mounted && generation == _generation) _failed = true;
    } finally {
      if (mounted && generation == _generation)
        setState(() => _loading = false);
    }
  }

  void _schedule(Duration duration, int generation) {
    if (!mounted ||
        generation != _generation ||
        _paused ||
        !_valid ||
        _codec == null ||
        _codec!.frameCount <= 1)
      return;
    final codec = _codec!;
    _timer = Timer(
      duration > Duration.zero ? duration : const Duration(milliseconds: 20),
      () async {
        _decodingCodecs.add(codec);
        try {
          final frame = await codec.getNextFrame();
          if (!mounted || generation != _generation || !_valid || _paused) {
            frame.image.dispose();
            return;
          }
          final old = _frame;
          setState(() => _frame = frame.image);
          _focusedUpdates?.add(null);
          old?.dispose();
          _schedule(frame.duration, generation);
        } catch (_) {
          if (mounted && generation == _generation) {
            _clear();
            setState(() => _failed = true);
          }
        } finally {
          _decodingCodecs.remove(codec);
          if (_codec != codec) codec.dispose();
        }
      },
    );
  }

  @override
  void dispose() {
    widget.changes?.removeListener(_sourceChanged);
    unawaited(_consentSubscription?.cancel());
    unawaited(_storeSubscription?.cancel());
    _clear();
    super.dispose();
  }

  Future<void> _openFocusedView() async {
    if (!_timelineAllowed || _frame == null || _focusedUpdates != null) return;
    final updates = StreamController<void>.broadcast();
    _focusedUpdates = updates;
    final message = widget.message!;
    final generation = _generation;
    bool current() =>
        mounted &&
        _timelineAllowed &&
        generation == _generation &&
        _frame != null;

    // Borrow the owner's current frame, never an ImageProvider or a second codec.
    // Async notifications also allow invalidation during an ancestor rebuild.
    Widget actions(
      BuildContext viewContext, {
      bool showClose = false,
    }) => StreamBuilder<void>(
      stream: updates.stream,
      builder: (context, _) => Material(
        color: Theme.of(context).colorScheme.surfaceContainer,
        borderRadius: BorderRadius.circular(8),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (current())
              PopupMenuButton<String>(
                tooltip: 'Share',
                icon: const Icon(Icons.share_outlined),
                itemBuilder: (_) => const [
                  PopupMenuItem(value: 'copy', child: Text('Copy link')),
                  PopupMenuItem(
                    value: 'open',
                    child: Text('Open link in browser'),
                  ),
                ],
                onSelected: (action) async {
                  if (!current()) return;
                  try {
                    if (action == 'copy') {
                      await Clipboard.setData(
                        ClipboardData(text: message.mediaUrl),
                      );
                    } else if (action == 'open' &&
                        !await launchUrl(
                          Uri.parse(message.mediaUrl),
                          mode: LaunchMode.externalApplication,
                        )) {
                      throw StateError('External browser unavailable');
                    }
                  } catch (_) {
                    if (!current() || !viewContext.mounted) return;
                    await AdaptiveDialog.show<void>(
                      viewContext,
                      title: 'Link action unavailable',
                      builder: (_) => const Text(
                        'Try copying the link or opening it in another browser.',
                      ),
                    );
                  }
                },
              ),
            if (showClose)
              IconButton(
                tooltip: 'Close',
                icon: const Icon(Icons.close_rounded),
                onPressed: () => Navigator.of(viewContext).pop(),
              ),
          ],
        ),
      ),
    );

    try {
      await Lightbox.show(
        context,
        aspectRatio: message.width / message.height,
        customWidget: StreamBuilder<void>(
          stream: updates.stream,
          builder: (context, _) => Material(
            type: MaterialType.transparency,
            child: current()
                ? Semantics(
                    image: true,
                    label: message.description ?? message.title ?? 'KLIPY GIF',
                    child: RawImage(image: _frame, fit: BoxFit.contain),
                  )
                : const Center(child: Text('GIF playback unavailable')),
          ),
        ),
        actionsBuilder: (context) => actions(context, showClose: true),
        mobileActionsBuilder: (context, _) =>
            Align(alignment: Alignment.bottomRight, child: actions(context)),
      );
    } finally {
      _focusedUpdates = null;
      await updates.close();
    }
  }

  @override
  Widget build(BuildContext context) {
    final message = widget.message;
    if (message == null) return const Text('Unsupported KLIPY message');
    if (widget.timeline) {
      final link = SelectableText.rich(
        TextSpan(
          children: [
            LinkSpan.create(
              message.mediaUrl,
              context: context,
              clientId: widget.clientId ?? '',
              destination: Uri.parse(message.mediaUrl),
            ),
          ],
        ),
      );
      if (!_timelineAllowed || !_loader.supported || _failed) {
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            link,
            if (widget.allowManualLoad &&
                widget.key != null &&
                _loader.supported &&
                (widget.isCurrent?.call() ?? true)) ...[
              TextButton(
                onPressed: _loading
                    ? null
                    : () {
                        if (widget.isCurrent?.call() == false ||
                            _storeEpoch != Preference.storeIncarnation)
                          return;
                        setState(() => _oneItemConsent = true);
                        unawaited(_load());
                      },
                child: const Text('Load once from KLIPY'),
              ),
              const Text(
                'Loading contacts KLIPY directly and may disclose your '
                'network address and viewing time. Room encryption does not '
                'hide this request. This choice does not enable autoplay.',
              ),
            ],
          ],
        );
      }
      return ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 320),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (_frame != null)
              SizedBox(
                width: 320,
                height: (320 * message.height / message.width).clamp(
                  40.0,
                  320.0,
                ),
                child: AccessibleInteractiveRegion(
                  semanticLabel: 'Open GIF in focused view',
                  onActivate: _openFocusedView,
                  child: Semantics(
                    image: true,
                    label: message.description ?? message.title ?? 'KLIPY GIF',
                    child: RawImage(
                      image: _frame,
                      width: 320,
                      height: (320 * message.height / message.width).clamp(
                        40.0,
                        320.0,
                      ),
                      fit: BoxFit.contain,
                    ),
                  ),
                ),
              )
            else
              SizedBox(
                width: 320,
                height: (320 * message.height / message.width).clamp(
                  40.0,
                  320.0,
                ),
                child: const Center(child: Text('Loading GIF from provider…')),
              ),
          ],
        ),
      );
    }
    if (widget.autoLoad) {
      return Semantics(
        label: message.description ?? message.title ?? 'KLIPY GIF',
        child: SizedBox(
          width: 320,
          height: 320,
          child: _frame != null
              ? RawImage(image: _frame, fit: BoxFit.contain)
              : Center(
                  child: Text(
                    _failed
                        ? 'Preview unavailable'
                        : _loading
                        ? 'Loading preview…'
                        : 'Preview unavailable on this platform',
                  ),
                ),
        ),
      );
    }
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 320),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('GIF from KLIPY'),
          if (message.title?.isNotEmpty == true)
            Text(message.title!, maxLines: 3, overflow: TextOverflow.ellipsis),
          if (message.description?.isNotEmpty == true)
            Text(
              message.description!,
              maxLines: 4,
              overflow: TextOverflow.ellipsis,
            ),
          if (_frame != null)
            RawImage(
              image: _frame,
              width: 320,
              height: (320 * message.height / message.width).clamp(40.0, 320.0),
              fit: BoxFit.contain,
            ),
          if (_loading)
            Semantics(
              liveRegion: true,
              child: const Text('Loading GIF from provider…'),
            ),
          if (_failed)
            const Text('Could not load this GIF. The message is unchanged.'),
          if (_frame == null && !_loading && _loader.supported)
            TextButton(
              onPressed: _load,
              child: Text(
                _failed ? 'Retry provider playback' : 'Load once from KLIPY',
              ),
            ),
          if (!_loader.supported)
            const Text(
              'Inline provider playback is unavailable on this platform.',
            ),
          const Text(
            'Loading contacts KLIPY directly and may disclose your network address and viewing time. Room encryption does not hide this request.',
          ),
          SelectableText(message.mediaUrl),
        ],
      ),
    );
  }
}
