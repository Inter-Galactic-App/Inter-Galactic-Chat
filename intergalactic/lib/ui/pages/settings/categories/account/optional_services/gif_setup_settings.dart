import 'package:flutter/material.dart';
import 'package:intergalactic/client/optional_services/optional_gif_v2.dart';
import 'package:intergalactic/config/account_gif_configuration.dart';
import 'package:intergalactic/config/account_integration_settings.dart';

/// Local configuration only. The owner selects the account's route after a
/// successful save; provider requests and consent remain outside this editor.
class GifSetupSettings extends StatefulWidget {
  const GifSetupSettings({
    required this.account,
    required this.configuration,
    required this.platform,
    required this.isCurrent,
    required this.onSaved,
    this.enabled = true,
    super.key,
  });

  final String account;
  final AccountGifConfiguration configuration;
  final String platform;
  final bool Function() isCurrent;
  final Future<void> Function(GifAccountSetup setup) onSaved;
  final bool enabled;

  @override
  State<GifSetupSettings> createState() => _GifSetupSettingsState();
}

class _GifSetupSettingsState extends State<GifSetupSettings> {
  final _keyController = TextEditingController();
  final _relayController = TextEditingController();
  final _reportingController = TextEditingController();
  GifAccountSource _source = GifAccountSource.app;
  String _provider = 'klipy';
  String _protocol = 'ig.gif.v2';
  String _mediaDelivery = 'direct-provider';
  bool _relayNeedsUpgrade = false;
  bool _permission = false;
  bool _busy = false;
  bool _saved = false;
  String? _error;
  int _binding = 0;

  bool get _current =>
      widget.enabled &&
      widget.configuration.isCurrentStore &&
      widget.isCurrent();

  bool get _canSave =>
      _current &&
      !_busy &&
      (_source == GifAccountSource.app ||
          _permission &&
              (_source == GifAccountSource.personal
                  ? _keyController.text.isNotEmpty
                  : _validRelayInput));

  bool get _validRelayInput {
    if (_protocol != 'ig.gif.v2' ||
        _relayController.text.trim().isEmpty ||
        _reportingController.text.trim().isEmpty)
      return false;
    try {
      OptionalGifV2Policy.personal(
        searchEndpoint: validateCustomIntegrationEndpoint(
          _relayController.text.trim(),
        ),
        mediaDelivery: _mediaDelivery,
        reportEndpoint: validateCustomIntegrationEndpoint(
          _reportingController.text.trim(),
        ),
        permissionConfirmed: _permission,
      );
      return true;
    } catch (_) {
      return false;
    }
  }

  String? get _searchOrigin {
    try {
      return validateCustomIntegrationEndpoint(
        _relayController.text.trim(),
      ).origin;
    } catch (_) {
      return null;
    }
  }

  String? get _reportingError {
    if (_reportingController.text.trim().isEmpty) return null;
    try {
      final report = validateCustomIntegrationEndpoint(
        _reportingController.text.trim(),
      );
      final origin = _searchOrigin;
      return origin != null && report.origin != origin
          ? 'Use the same HTTPS origin as the search URL.'
          : null;
    } catch (_) {
      return 'Enter a valid HTTPS reporting URL without credentials.';
    }
  }

  @override
  void initState() {
    super.initState();
    _readSetup();
  }

  void _readSetup() {
    final setup = widget.configuration.read(widget.account);
    _source = setup?.source ?? GifAccountSource.app;
    _provider = setup?.provider ?? 'klipy';
    _protocol = setup?.protocol ?? 'ig.gif.v2';
    _mediaDelivery = setup?.mediaDelivery ?? 'direct-provider';
    _relayController.text = setup?.endpoint?.toString() ?? '';
    _reportingController.text = setup?.reportingEndpoint?.toString() ?? '';
    _relayNeedsUpgrade =
        setup?.source == GifAccountSource.relay &&
        (setup?.protocol != 'ig.gif.v2' ||
            setup?.profile != 'klipy.relay-link.v1' ||
            setup?.reportingProtocol != 'ig.gif.share.v1' ||
            setup?.reportingEndpoint == null);
    _keyController.clear();
    _permission = false;
    _busy = false;
    _saved = false;
    _error = null;
  }

  @override
  void didUpdateWidget(covariant GifSetupSettings oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.account != widget.account ||
        !identical(oldWidget.configuration, widget.configuration) ||
        oldWidget.platform != widget.platform) {
      _binding++;
      _readSetup();
    }
  }

  void _chooseSource(GifAccountSource? source) {
    if (!_current || _busy || source == null) return;
    setState(() {
      _source = source;
      if (source != GifAccountSource.personal) _provider = 'klipy';
      _permission = false;
      _keyController.clear();
      _saved = false;
      _error = null;
    });
  }

  Future<void> _save() async {
    if (!_canSave) return;
    final account = widget.account;
    final configuration = widget.configuration;
    final platform = widget.platform;
    final binding = _binding;
    final onSaved = widget.onSaved;
    final source = _source;
    final provider = _provider;
    final key = _keyController.text;
    final relay = _relayController.text.trim();
    final reporting = _reportingController.text.trim();
    final protocol = _protocol;
    final mediaDelivery = _mediaDelivery;
    final permission = _permission;
    bool sameBinding() =>
        mounted &&
        binding == _binding &&
        account == widget.account &&
        identical(configuration, widget.configuration) &&
        platform == widget.platform;
    bool current() => sameBinding() && _current;

    setState(() {
      _busy = true;
      _saved = false;
      _error = null;
      _keyController.clear();
    });
    try {
      if (!current()) return;
      final save = switch (source) {
        GifAccountSource.app => configuration.saveApp(account),
        GifAccountSource.personal => configuration.savePersonal(
          account,
          provider: provider,
          key: key,
          permissionConfirmed: permission,
          platform: platform,
        ),
        GifAccountSource.relay => configuration.saveRelay(
          account,
          provider: provider,
          endpoint: relay,
          protocol: protocol,
          mediaDelivery: mediaDelivery,
          permissionConfirmed: permission,
          profile: 'klipy.relay-link.v1',
          reportingEndpoint: reporting,
          reportingProtocol: 'ig.gif.share.v1',
        ),
      };
      final generation = configuration.generation(account);
      await save;
      if (!current() || configuration.generation(account) != generation) return;
      final setup = configuration.read(account);
      if (setup == null || !configuration.isAvailable(account)) {
        throw StateError('GIF setup is unavailable.');
      }
      await onSaved(setup);
      if (!current()) return;
      setState(() {
        _saved = true;
        if (source == GifAccountSource.relay) _relayNeedsUpgrade = false;
      });
    } catch (_) {
      if (current()) {
        setState(() => _error = 'Could not save GIF setup. Please try again.');
      }
    } finally {
      if (sameBinding()) setState(() => _busy = false);
    }
  }

  Future<void> _retryCleanup() async {
    if (!_current || _busy) return;
    final configuration = widget.configuration;
    final account = widget.account;
    final binding = _binding;
    bool sameBinding() =>
        mounted &&
        binding == _binding &&
        account == widget.account &&
        identical(configuration, widget.configuration);
    setState(() {
      _busy = true;
      _error = null;
      _saved = false;
    });
    try {
      await configuration.retryCleanup(account);
    } catch (_) {
      if (sameBinding() && _current) {
        setState(
          () => _error = 'Local GIF storage needs another cleanup attempt.',
        );
      }
    } finally {
      if (sameBinding()) setState(() => _busy = false);
    }
  }

  @override
  void dispose() {
    _binding++;
    _keyController.dispose();
    _relayController.dispose();
    _reportingController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final editable = _current && !_busy;
    final setup = widget.configuration.read(widget.account);
    final needsCleanup =
        setup != null && !widget.configuration.isAvailable(widget.account);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('GIF setup for ${widget.account}'),
        const SizedBox(height: 12),
        DropdownButtonFormField<GifAccountSource>(
          key: ValueKey('gif-setup-source-$_binding'),
          initialValue: _source,
          decoration: const InputDecoration(labelText: 'GIF setup source'),
          items: const [
            DropdownMenuItem(
              value: GifAccountSource.app,
              child: Text('App KLIPY client'),
            ),
            DropdownMenuItem(
              value: GifAccountSource.personal,
              child: Text('Personal provider key'),
            ),
            DropdownMenuItem(
              value: GifAccountSource.relay,
              child: Text('Configured relay'),
            ),
          ],
          onChanged: editable ? _chooseSource : null,
        ),
        const SizedBox(height: 12),
        if (_source == GifAccountSource.app)
          const Text(
            'Uses the eligible app KLIPY client when available. Saving does not enable searches.',
          ),
        if (_source == GifAccountSource.personal) ...[
          DropdownButtonFormField<String>(
            key: ValueKey('gif-setup-provider-$_binding'),
            initialValue: _provider,
            decoration: const InputDecoration(labelText: 'GIF provider'),
            items: const [
              DropdownMenuItem(value: 'klipy', child: Text('KLIPY')),
              DropdownMenuItem(value: 'giphy', child: Text('GIPHY')),
            ],
            onChanged: !editable
                ? null
                : (value) {
                    if (value == null || !_current) return;
                    setState(() {
                      _provider = value;
                      _permission = false;
                      _saved = false;
                      _error = null;
                      _keyController.clear();
                    });
                  },
          ),
          const SizedBox(height: 12),
          TextField(
            key: const ValueKey('gif-setup-key'),
            controller: _keyController,
            enabled: editable,
            obscureText: true,
            autocorrect: false,
            enableSuggestions: false,
            enableIMEPersonalizedLearning: false,
            decoration: InputDecoration(
              labelText: setup?.source == GifAccountSource.personal
                  ? 'Replacement client API key'
                  : 'Client API key',
              helperText: 'Saved keys are never shown here.',
            ),
            onChanged: (_) => setState(() {
              _saved = false;
              _error = null;
            }),
          ),
          CheckboxListTile(
            key: const ValueKey('gif-setup-permission'),
            value: _permission,
            contentPadding: EdgeInsets.zero,
            controlAffinity: ListTileControlAffinity.leading,
            title: Text(
              'I own this provider application/key and have permission for direct end-user use on ${widget.platform}.',
            ),
            onChanged: !editable
                ? null
                : (value) => setState(() => _permission = value == true),
          ),
          const Text(
            'This confirmation does not verify the key with the provider. Administrative or server-only secrets are not supported.',
          ),
        ],
        if (_source == GifAccountSource.relay) ...[
          const Text('Relay provider: KLIPY'),
          if (_relayNeedsUpgrade) ...[
            const SizedBox(height: 8),
            const Text(
              'Upgrade required. The saved relay is retained. Ask its operator for the supported v2 search and confirmed-share URLs before using it.',
            ),
          ],
          const SizedBox(height: 12),
          TextField(
            key: const ValueKey('gif-setup-relay'),
            controller: _relayController,
            enabled: editable,
            autocorrect: false,
            keyboardType: TextInputType.url,
            maxLength: 2048,
            decoration: const InputDecoration(
              labelText: 'Exact HTTPS search URL',
              helperText:
                  'Use the operator’s search URL. No routes are guessed.',
            ),
            onChanged: (_) => setState(() {
              _permission = false;
              _saved = false;
              _error = null;
            }),
          ),
          const SizedBox(height: 8),
          Text(
            'Search origin: ${_searchOrigin ?? 'enter a valid HTTPS search URL'}',
          ),
          const SizedBox(height: 12),
          DropdownButtonFormField<String>(
            key: ValueKey('gif-setup-protocol-$_binding'),
            initialValue: _protocol,
            decoration: const InputDecoration(labelText: 'Relay protocol'),
            items: [
              const DropdownMenuItem(
                value: 'ig.gif.v2',
                child: Text('Inter Galactic GIF v2'),
              ),
              if (_protocol != 'ig.gif.v2')
                DropdownMenuItem(
                  value: _protocol,
                  enabled: false,
                  child: const Text('Saved relay protocol (upgrade required)'),
                ),
            ],
            onChanged: !editable
                ? null
                : (value) {
                    if (value == null || !_current) return;
                    setState(() {
                      _protocol = value;
                      _permission = false;
                      _saved = false;
                    });
                  },
          ),
          const SizedBox(height: 12),
          const Text('Profile: klipy.relay-link.v1'),
          const SizedBox(height: 12),
          DropdownButtonFormField<String>(
            key: ValueKey('gif-setup-delivery-$_binding'),
            initialValue: _mediaDelivery,
            decoration: const InputDecoration(labelText: 'Media delivery'),
            items: const [
              DropdownMenuItem(
                value: 'direct-provider',
                child: Text('Direct from provider'),
              ),
              DropdownMenuItem(
                value: 'same-origin-relay',
                child: Text('Through this relay'),
              ),
            ],
            onChanged: !editable
                ? null
                : (value) {
                    if (value == null || !_current) return;
                    setState(() {
                      _mediaDelivery = value;
                      _permission = false;
                      _saved = false;
                    });
                  },
          ),
          const SizedBox(height: 12),
          TextField(
            key: const ValueKey('gif-setup-reporting'),
            controller: _reportingController,
            enabled: editable,
            autocorrect: false,
            keyboardType: TextInputType.url,
            maxLength: 2048,
            decoration: InputDecoration(
              labelText: 'Exact confirmed-share reporting URL',
              helperText:
                  'Use the operator’s exact URL on the same search origin.',
              errorText: _reportingError,
            ),
            onChanged: (_) => setState(() {
              _permission = false;
              _saved = false;
              _error = null;
            }),
          ),
          const SizedBox(height: 8),
          const Text(
            'Reporting protocol: ig.gif.share.v1. A report is attempted only after a confirmed share.',
          ),
          CheckboxListTile(
            key: const ValueKey('gif-setup-permission'),
            value: _permission,
            contentPadding: EdgeInsets.zero,
            controlAffinity: ListTileControlAffinity.leading,
            title: const Text(
              'The relay operator has permission for this provider API, the selected media delivery and confirmed-share reporting.',
            ),
            onChanged: !editable
                ? null
                : (value) => setState(() => _permission = value == true),
          ),
          const Text(
            'Provider keys stay with the operator. This app does not send your personal key to the relay.',
          ),
        ],
        const SizedBox(height: 12),
        const Text(
          'Saving stays on this device. Search and playback need separate consent. GIPHY recipients need their own eligible configuration to play cards; otherwise they see a link and setup prompt.',
        ),
        if (_error != null) ...[
          const SizedBox(height: 8),
          Semantics(liveRegion: true, child: Text(_error!)),
        ],
        if (_saved) ...[
          const SizedBox(height: 8),
          Semantics(
            liveRegion: true,
            child: const Text('GIF setup saved locally.'),
          ),
        ],
        const SizedBox(height: 12),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: FilledButton.icon(
            key: const ValueKey('gif-setup-save'),
            onPressed: _canSave ? _save : null,
            icon: Icon(_busy ? Icons.hourglass_top : Icons.save_outlined),
            label: Text(_busy ? 'Saving GIF setup…' : 'Save GIF setup'),
          ),
        ),
        if (needsCleanup)
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: TextButton(
              key: const ValueKey('gif-setup-cleanup'),
              onPressed: editable ? _retryCleanup : null,
              child: const Text('Retry local storage cleanup'),
            ),
          ),
      ],
    );
  }
}
