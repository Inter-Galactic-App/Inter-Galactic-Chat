import 'dart:ui';

import 'package:intergalactic/config/layout_config.dart';
import 'package:intergalactic/client/components/gif/klipy_media_loader.dart';
import 'package:intergalactic/ui/molecules/klipy_message_card.dart';
import 'package:intergalactic/ui/molecules/giphy_message_card.dart';
import 'package:intergalactic/client/components/gif/gif_account_runtime.dart';
import 'package:flutter/material.dart';

import 'package:tiamat/tiamat.dart' as tiamat;
import '../../utils/debounce.dart';
import '../../client/components/gif/gif_search_result.dart';

class GifPicker extends StatefulWidget {
  const GifPicker({
    super.key,
    this.gifPicked,
    this.search,
    this.prepareSearch,
    this.onPrepared,
    this.focus,
    this.searchController,
    this.previewLoader,
    this.active = true,
    this.showSearchBar = true,
    this.placeholderText = "Search KLIPY",
  });
  final KlipyMediaLoader? previewLoader;
  // Retain the bounded feed across tabs, not hidden preview widgets/codecs.
  final bool active;
  final Future<void> Function(GifSearchResult gif)? gifPicked;
  final Future<List<GifSearchResult>> Function(String query)? search;
  final Future<String> Function()? prepareSearch;
  final ValueChanged<String>? onPrepared;
  final FocusNode? focus;
  final TextEditingController? searchController;
  final bool showSearchBar;

  final String placeholderText;

  @override
  State<GifPicker> createState() => _GifPickerState();
}

class _GifPickerState extends State<GifPicker>
    with AutomaticKeepAliveClientMixin<GifPicker> {
  @override
  bool get wantKeepAlive => true;
  List<GifSearchResult>? searchResult;
  bool searching = false;
  bool sending = false;
  bool _failed = false;
  GifSearchConsentRequest? _consentRequest;
  bool _consentDeferred = false;
  String? _searchPlaceholder;
  bool _needsSearch = true;
  int _epoch = 0;

  final TextEditingController _textController = TextEditingController();
  Debouncer debouce = Debouncer(delay: const Duration(milliseconds: 500));

  @override
  void initState() {
    super.initState();
    prevText = activeSearchController.text;
    activeSearchController.addListener(onTextChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _needsSearch)
        doSearch(activeSearchController.text, ++_epoch);
    });
  }

  @override
  void didUpdateWidget(covariant GifPicker oldWidget) {
    super.didUpdateWidget(oldWidget);
    final oldController = oldWidget.searchController ?? _textController;
    if (oldController != activeSearchController) {
      oldController.removeListener(onTextChanged);
      activeSearchController.addListener(onTextChanged);
      onTextChanged();
    }
    if (!widget.active) {
      debouce.cancel();
    } else if (!oldWidget.active && _needsSearch) {
      doSearch(activeSearchController.text, ++_epoch);
    }
  }

  @override
  void dispose() {
    _epoch++;
    debouce.cancel();
    activeSearchController.removeListener(onTextChanged);
    _textController.dispose();
    super.dispose();
  }

  TextEditingController get activeSearchController =>
      widget.searchController ?? _textController;

  String prevText = "";
  void onTextChanged() {
    if (activeSearchController.text == prevText) {
      return;
    }

    prevText = activeSearchController.text;
    final epoch = ++_epoch;
    final query = prevText;
    _needsSearch = true;
    debouce.cancel();
    setState(() {
      searching = true;
      searchResult = null;
      _failed = false;
      _consentRequest = null;
      _consentDeferred = false;
    });
    if (!widget.active) return;
    if (query.isEmpty) {
      doSearch(query, epoch);
    } else {
      debouce.run(() => doSearch(query, epoch));
    }
  }

  Future<void> doSearch(
    String query,
    int epoch, {
    GifSearchConsentRequest? acceptedConsent,
  }) async {
    if (!mounted || epoch != _epoch || !widget.active) return;
    _needsSearch = false;
    setState(() {
      searching = true;
      searchResult = null;
      _failed = false;
      _consentRequest = null;
      _consentDeferred = false;
    });
    bool current() =>
        mounted &&
        epoch == _epoch &&
        widget.active &&
        activeSearchController.text == query;
    try {
      if (acceptedConsent != null) {
        await acceptedConsent.grant();
        if (!current()) {
          if (mounted && epoch == _epoch && !widget.active) {
            _needsSearch = true;
          }
          return;
        }
      }
      if (widget.prepareSearch case final prepare?) {
        final label = await prepare();
        if (!current()) return;
        setState(() => _searchPlaceholder = label);
        widget.onPrepared?.call(label);
        await WidgetsBinding.instance.endOfFrame;
        if (!current()) return;
      }
      final value = await widget.search?.call(query) ?? <GifSearchResult>[];
      if (!mounted || epoch != _epoch || activeSearchController.text != query)
        return;
      if (value.any(
        (e) =>
            e.giphyResult == null &&
            (e.providerMessage == null || e.previewMessage == null),
      ))
        throw StateError('Unsupported feed');
      setState(() => searchResult = value);
    } on GifSearchConsentRequest catch (request) {
      if (current()) {
        setState(() => _consentRequest = request);
      } else if (mounted && epoch == _epoch && !widget.active) {
        _needsSearch = true;
      }
    } catch (_) {
      if (mounted && epoch == _epoch)
        setState(() {
          _failed = true;
          searchResult = [];
        });
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    if (!widget.active) return const SizedBox.shrink();
    return Stack(
      children: [
        buildContent(context),
        if (sending)
          IgnorePointer(
            ignoring: !sending,
            child: AnimatedOpacity(
              opacity: sending ? 1 : 0,
              duration: const Duration(milliseconds: 100),
              child: BackdropFilter(
                filter: ImageFilter.blur(
                  sigmaX: 2,
                  sigmaY: 2,
                  tileMode: TileMode.repeated,
                ),
                child: Container(
                  color: Colors.black.withAlpha(100),
                  child: const Center(
                    child: SizedBox(
                      width: 50,
                      height: 50,
                      child: CircularProgressIndicator(),
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }

  Widget buildContent(BuildContext context) {
    return Column(
      children: [
        if (widget.showSearchBar) buildSearchBar(),
        buildSearch(context),
      ],
    );
  }

  Widget buildSearchBar() {
    if (!Layout.desktop) {
      return tiamat.Tile.low(
        child: Padding(
          padding: const EdgeInsets.all(8.0),
          child: TextField(
            controller: activeSearchController,
            focusNode: widget.focus,
            textAlignVertical: TextAlignVertical.center,
            decoration: InputDecoration(
              icon: const Icon(Icons.search),
              isDense: true,
              border: InputBorder.none,
              contentPadding: EdgeInsets.zero,
              hintText: _searchPlaceholder ?? widget.placeholderText,
            ),
          ),
        ),
      );
    }

    final scheme = Theme.of(context).colorScheme;

    return Padding(
      padding: EdgeInsets.fromLTRB(
        Layout.desktop ? 8 : 0,
        Layout.desktop ? 4 : 0,
        Layout.desktop ? 8 : 0,
        Layout.desktop ? 6 : 0,
      ),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: scheme.surfaceContainerLowest,
          borderRadius: BorderRadius.circular(Layout.desktop ? 6 : 0),
          border: Layout.desktop
              ? Border.all(color: scheme.outlineVariant.withValues(alpha: 0.34))
              : null,
        ),
        child: Padding(
          padding: EdgeInsets.all(Layout.desktop ? 0 : 8.0),
          child: SizedBox(
            height: Layout.desktop ? 36 : null,
            child: TextField(
              controller: activeSearchController,
              focusNode: widget.focus,
              textAlignVertical: TextAlignVertical.center,
              decoration: InputDecoration(
                icon: const Icon(Icons.search),
                isDense: true,
                border: InputBorder.none,
                contentPadding: EdgeInsets.zero,
                hintText: _searchPlaceholder ?? widget.placeholderText,
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget buildSearch(BuildContext context) {
    if (_consentRequest case final request?) {
      final epoch = _epoch;
      final query = activeSearchController.text;
      bool current() =>
          mounted &&
          widget.active &&
          epoch == _epoch &&
          activeSearchController.text == query &&
          identical(_consentRequest, request);
      return Expanded(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (_consentDeferred) ...[
                  const Text('GIF search is paused until you allow it.'),
                  TextButton(
                    onPressed: () {
                      if (current()) setState(() => _consentDeferred = false);
                    },
                    child: const Text('Review consent'),
                  ),
                ] else ...[
                  Text(
                    'Allow ${request.providerLabel} GIF search?',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'Your search text will be sent to ${request.operator} using '
                    '${request.source} delivery (${request.delivery}). '
                    'Confirmed shares may be reported using ${request.reporting}.',
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    children: [
                      FilledButton(
                        onPressed: () {
                          if (current() && !_consentDeferred) {
                            doSearch(query, epoch, acceptedConsent: request);
                          }
                        },
                        child: const Text('Allow'),
                      ),
                      TextButton(
                        onPressed: () {
                          if (current()) {
                            setState(() => _consentDeferred = true);
                          }
                        },
                        child: const Text('Not now'),
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),
        ),
      );
    }
    if (_failed) {
      return Expanded(
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text(
                'GIF search is unavailable. Review this account’s GIF search consent in General > Media settings.',
              ),
              TextButton(
                onPressed: () =>
                    doSearch(activeSearchController.text, ++_epoch),
                child: const Text('Retry'),
              ),
            ],
          ),
        ),
      );
    }
    if (!searching) {
      return const Expanded(child: SizedBox());
    }

    if (searchResult == null)
      return const Expanded(child: Center(child: CircularProgressIndicator()));

    if (searchResult!.isEmpty) {
      return const Expanded(
        child: Center(child: Text('No GIFs found. Try another search.')),
      );
    }

    return Expanded(
      child: Padding(
        padding: const EdgeInsets.all(8.0),
        child: GridView.builder(
          gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
            maxCrossAxisExtent: 300,
            mainAxisSpacing: 8,
            crossAxisSpacing: 8,
          ),
          padding: EdgeInsetsGeometry.all(0),
          itemCount: searchResult!.length,
          itemBuilder: (context, index) {
            var result = searchResult!.elementAt(index);
            return MouseRegion(
              cursor: SystemMouseCursors.click,
              child: InkWell(
                onTap: result.giphyResult == null
                    ? () => sendGif(result)
                    : null,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(8),
                  child: AspectRatio(
                    aspectRatio: result.x / result.y,
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        result.giphyResult != null
                            ? GiphyMessageCard(
                                previewOnly: true,
                                key: ValueKey((_epoch, index)),
                                message: result.giphyResult!.message,
                                resolve: (_, {required manualConsent}) async =>
                                    result.isCurrent?.call() == false
                                    ? null
                                    : result.giphyResult,
                                fetch:
                                    result.mediaFetch ??
                                    (_) async => throw StateError(
                                      'GIF media unavailable',
                                    ),
                                isCurrent: result.isCurrent ?? () => true,
                                scopedFetch: result.scopedMediaFetch,
                                binding: result,
                                changes: result.changes,
                                onSelected: () => sendGif(result),
                                autoLoad: true,
                                loader: widget.previewLoader,
                              )
                            : KlipyMessageCard(
                                key: ValueKey((_epoch, index)),
                                message: result.previewMessage,
                                loader: widget.previewLoader,
                                autoLoad: true,
                                fetch: result.mediaFetch,
                                scopedFetch: result.scopedMediaFetch,
                                isCurrent: result.isCurrent,
                                changes: result.changes,
                              ),
                        if (result.attributionLabel case final credit?)
                          Positioned(
                            left: 0,
                            right: 0,
                            bottom: 0,
                            child: tiamat.Tooltip(
                              text: credit,
                              child: ColoredBox(
                                color: Theme.of(
                                  context,
                                ).colorScheme.surface.withValues(alpha: 0.94),
                                child: Padding(
                                  padding: const EdgeInsets.all(4),
                                  child: Text(
                                    credit,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: Theme.of(
                                      context,
                                    ).textTheme.labelSmall,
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
          },
        ),
      ),
    );
  }

  Future<void> sendGif(GifSearchResult gif) async {
    if (sending || !mounted) return;
    setState(() {
      sending = true;
    });

    try {
      await widget.gifPicked?.call(gif);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
          SnackBar(
            content: Text("The GIF link was not sent. You can try again."),
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          sending = false;
        });
      }
    }
  }
}
