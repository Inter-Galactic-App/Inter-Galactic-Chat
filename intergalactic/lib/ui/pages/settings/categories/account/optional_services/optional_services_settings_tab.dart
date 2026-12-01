import 'package:flutter/material.dart';
import 'package:intergalactic/client/client_manager.dart';
import 'package:intergalactic/client/matrix/matrix_client.dart';
import 'package:intergalactic/config/account_gif_configuration.dart';
import 'package:intergalactic/config/account_integration_settings.dart';
import 'package:intergalactic/config/app_globals.dart';
import 'package:intergalactic/config/homeserver_service_registry.dart';
import 'package:intergalactic/config/preferences.dart';
import 'package:intergalactic/config/layout_config.dart';
import 'package:intergalactic/ui/mobile/mobile_surface.dart';
import 'package:intergalactic/ui/navigation/adaptive_dialog.dart';
import 'package:intergalactic/ui/pages/settings/categories/app/setting_row.dart';
import 'package:intergalactic/ui/pages/settings/categories/app/string_preference_options.dart';
import 'package:intergalactic/ui/pages/settings/settings_account_scope.dart';
import 'package:intergalactic/ui/pages/settings/settings_status_components.dart';

import 'optional_services_strings.dart';
import 'gif_setup_settings.dart';

/// Presentation only: the manager remains the owner of registry/session/store
/// binding. Opening settings does not refresh discovery or activate a consumer.
class OptionalServicesSettingsTab extends StatefulWidget {
  const OptionalServicesSettingsTab({required this.clientManager, super.key});
  final ClientManager clientManager;

  @override
  State<OptionalServicesSettingsTab> createState() =>
      _OptionalServicesSettingsTabState();
}

class _OptionalServicesSettingsTabState
    extends State<OptionalServicesSettingsTab> {
  @override
  Widget build(BuildContext context) {
    final client = SettingsAccountScope.selectedClientOf(
      context,
      widget.clientManager,
    );
    final registry = client == null
        ? null
        : widget.clientManager.optionalServiceRegistry(client);
    if (registry == null) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SettingsStatePanel(
            icon: Icons.info_outline,
            title: client is MatrixClient
                ? OptionalServicesStrings.optionalServicesAccountUnavailable
                : OptionalServicesStrings.optionalServicesNoAccount,
            description: client is MatrixClient
                ? OptionalServicesStrings
                      .optionalServicesAccountUnavailableDetail
                : OptionalServicesStrings.optionalServicesNoAccountDetail,
            action: client is MatrixClient
                ? TextButton(
                    onPressed: () => setState(() {}),
                    child: Text(OptionalServicesStrings.optionalServicesRetry),
                  )
                : null,
          ),
          const _DirectPreviewFallbackSettings(),
        ],
      );
    }
    return OptionalServicesAccountPanel(
      key: ObjectKey(registry),
      registry: registry,
      gifConfiguration: client == null
          ? null
          : widget.clientManager.gifConfiguration(client),
      gifPlatform: widget.clientManager.gifPlatform,
    );
  }
}

/// One account-bound view, also usable in isolated presentation fixtures with
/// a real registry. No endpoint, credential or consumer is owned by this widget.
class OptionalServicesAccountPanel extends StatefulWidget {
  const OptionalServicesAccountPanel({
    required this.registry,
    this.gifConfiguration,
    this.gifPlatform = 'windows',
    super.key,
  });
  final HomeserverServiceRegistry registry;
  final AccountGifConfiguration? gifConfiguration;
  final String gifPlatform;

  @override
  State<OptionalServicesAccountPanel> createState() =>
      _OptionalServicesAccountPanelState();
}

class _OptionalServicesAccountPanelState
    extends State<OptionalServicesAccountPanel> {
  final _custom = <OptionalIntegration, bool>{};
  final _errors = <OptionalIntegration, String>{};
  final _saving = <OptionalIntegration>{};
  final _controllers = <OptionalIntegration, TextEditingController>{};
  final _focus = <OptionalIntegration, FocusNode>{};
  bool _refreshing = false;

  HomeserverServiceRegistry get registry => widget.registry;
  bool get _current =>
      registry.session.isCurrent &&
      registry.hasCurrentStore &&
      registry.settings.migrationReady;

  @override
  void initState() {
    super.initState();
    _bind();
  }

  void _bind() {
    for (final feature in OptionalIntegration.values) {
      final choice = registry.settings.read(registry.matrixUserId, feature);
      _custom[feature] = choice.mode == IntegrationMode.custom;
      _controllers[feature] = TextEditingController(
        text: choice.endpoint?.toString() ?? '',
      );
      _focus[feature] = FocusNode();
    }
    registry.addListener(_changed);
  }

  void _unbind(HomeserverServiceRegistry old) {
    old.removeListener(_changed);
    for (final controller in _controllers.values) {
      controller.dispose();
    }
    for (final node in _focus.values) {
      node.dispose();
    }
    _controllers.clear();
    _focus.clear();
  }

  @override
  void didUpdateWidget(covariant OptionalServicesAccountPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.registry, registry)) {
      _unbind(oldWidget.registry);
      _custom.clear();
      _errors.clear();
      _saving.clear();
      _refreshing = false;
      _bind();
    }
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _unbind(registry);
    super.dispose();
  }

  Future<void> _save(
    OptionalIntegration feature,
    AccountIntegrationChoice choice, {
    bool legacy = false,
  }) async {
    if (!_current) {
      _changed();
      return;
    }
    if (_saving.contains(feature)) return;
    final owner = registry;
    final submittedText = _controllers[feature]!.text;
    setState(() {
      _saving.add(feature);
      _errors.remove(feature);
    });
    try {
      if (legacy) {
        await owner.settings.assignLegacyGifRelay(owner.matrixUserId);
      } else {
        await owner.save(feature, choice);
      }
      if (!mounted || !identical(owner, registry) || !_current) return;
      setState(() {
        _custom[feature] = choice.mode == IntegrationMode.custom;
        if (legacy ||
            (choice.mode == IntegrationMode.custom &&
                _controllers[feature]!.text == submittedText))
          _controllers[feature]!.text =
              owner.settings
                  .read(owner.matrixUserId, feature)
                  .endpoint
                  ?.toString() ??
              '';
      });
    } catch (_) {
      if (mounted && identical(owner, registry) && _current) {
        setState(() {
          _errors[feature] = OptionalServicesStrings.optionalServicesSaveFailed;
        });
      }
    } finally {
      if (mounted && identical(owner, registry))
        setState(() {
          _saving.remove(feature);
        });
    }
  }

  void _saveCustom(OptionalIntegration feature) {
    try {
      final choice = AccountIntegrationChoice.custom(
        _controllers[feature]!.text.trim(),
      );
      _save(feature, choice);
    } on FormatException {
      setState(() {
        _errors[feature] = OptionalServicesStrings.optionalServicesInvalidUrl;
      });
    }
  }

  Future<void> _refresh() async {
    if (_refreshing || !_current || !registry.discoverySupported) return;
    final owner = registry;
    setState(() {
      _refreshing = true;
    });
    try {
      await owner.refresh();
    } catch (_) {
    } finally {
      if (mounted && identical(owner, registry))
        setState(() {
          _refreshing = false;
        });
    }
  }

  Future<void> _reviewLegacy() async {
    final owner = registry;
    final relay = owner.settings.retainedLegacyGifRelay;
    final assign = await AdaptiveDialog.show<String>(
      context,
      title: OptionalServicesStrings.optionalServicesLegacyReview,
      builder: (context) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(OptionalServicesStrings.optionalServicesLegacyAccount),
          SelectableText(owner.matrixUserId),
          if (relay != null) ...[
            const SizedBox(height: 16),
            SelectableText(relay),
            const SizedBox(height: 12),
            FilledButton(
              onPressed: () => Navigator.of(context).pop('relay'),
              child: Text(OptionalServicesStrings.optionalServicesAssignRelay),
            ),
          ],
          if (owner.settings.hasRetainedLegacyGifKey) ...[
            const SizedBox(height: 16),
            Text(OptionalServicesStrings.optionalServicesRetainedKeyDetail),
            if (owner.settings.retainedLegacyGifKeyAccount == null)
              FilledButton(
                onPressed: () => Navigator.of(context).pop('key'),
                child: Text(OptionalServicesStrings.optionalServicesAssignKey),
              )
            else if (owner.settings.retainedLegacyGifKeyAccount ==
                owner.matrixUserId)
              TextButton(
                onPressed: () => Navigator.of(context).pop('clearKey'),
                child: Text(OptionalServicesStrings.optionalServicesClearKey),
              )
            else
              Text(OptionalServicesStrings.optionalServicesKeyOtherAccount),
          ],
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: Text(OptionalServicesStrings.optionalServicesClose),
          ),
        ],
      ),
    );
    if (assign == null || !mounted || !identical(owner, registry) || !_current)
      return;
    if (assign == 'relay' && relay != null) {
      await _save(
        OptionalIntegration.gif,
        AccountIntegrationChoice.custom(relay),
        legacy: true,
      );
      return;
    }
    try {
      if (assign == 'key')
        await owner.settings.assignLegacyGifKey(owner.matrixUserId);
      if (assign == 'clearKey')
        await owner.settings.clearLegacyGifKeyAssignment(owner.matrixUserId);
    } catch (_) {
      if (mounted && identical(owner, registry) && _current) {
        setState(
          () => _errors[OptionalIntegration.gif] =
              OptionalServicesStrings.optionalServicesSaveFailed,
        );
      }
    }
    _changed();
  }

  String _statusLabel(
    OptionalIntegration feature,
    AccountIntegrationChoice choice,
    OptionalServiceSelection selection,
  ) {
    if (_saving.contains(feature))
      return OptionalServicesStrings.optionalServicesSaving;
    if (_custom[feature] == true &&
        (choice.mode != IntegrationMode.custom ||
            _controllers[feature]!.text.trim() != choice.endpoint.toString())) {
      return OptionalServicesStrings.optionalServicesDraft;
    }
    if (choice.mode == IntegrationMode.off)
      return OptionalServicesStrings.optionalServicesOff;
    if (choice.mode == IntegrationMode.custom)
      return OptionalServicesStrings.optionalServicesSaved;
    if (!registry.discoverySupported)
      return OptionalServicesStrings.optionalServicesInactive;
    if (selection.endpoint != null)
      return OptionalServicesStrings.optionalServicesAvailable;
    return switch (registry.observedStateFor(feature)) {
      ServiceDiscoveryState.loading =>
        OptionalServicesStrings.optionalServicesChecking,
      ServiceDiscoveryState.available =>
        OptionalServicesStrings.optionalServicesRevalidated,
      ServiceDiscoveryState.absent =>
        OptionalServicesStrings.optionalServicesNotOffered,
      _ => OptionalServicesStrings.optionalServicesUnavailable,
    };
  }

  Widget _section(OptionalIntegration feature) {
    final choice = registry.settings.read(registry.matrixUserId, feature);
    final selection = registry.selection(feature);
    final editingCustom = _custom[feature] == true;
    final busy = _saving.contains(feature);
    final selectedMode = editingCustom ? IntegrationMode.custom : choice.mode;
    final gif = feature == OptionalIntegration.gif;
    final title = gif
        ? OptionalServicesStrings.optionalServicesGif
        : OptionalServicesStrings.optionalServicesPreview;
    final status = _statusLabel(feature, choice, selection);
    final section = SettingsSection(
      title: title,
      showDivider: Layout.desktop,
      children: [
        SettingsControlRow(
          title: title,
          description: gif
              ? OptionalServicesStrings.optionalServicesGifDetail
              : OptionalServicesStrings.optionalServicesPreviewDetail,
          searchAnchorId: gif
              ? 'optional-services-gif'
              : 'optional-services-preview',
          trailing: SettingsStatusChip(
            icon: busy
                ? Icons.hourglass_top
                : choice.mode == IntegrationMode.off
                ? Icons.remove_circle_outline
                : Icons.info_outline,
            label: status,
            compactLabel: status,
            semanticLabel: '$title: $status',
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final mode in IntegrationMode.values)
                    ChoiceChip(
                      materialTapTargetSize: MaterialTapTargetSize.padded,
                      key: ValueKey('${feature.name}-${mode.name}'),
                      label: Text(switch (mode) {
                        IntegrationMode.homeserver =>
                          OptionalServicesStrings.optionalServicesHomeserver,
                        IntegrationMode.custom =>
                          OptionalServicesStrings.optionalServicesCustom,
                        IntegrationMode.off =>
                          OptionalServicesStrings.optionalServicesOff,
                      }),
                      selected: selectedMode == mode,
                      onSelected: !_current || busy
                          ? null
                          : (_) {
                              if (mode == IntegrationMode.custom) {
                                setState(() {
                                  _custom[feature] = true;
                                  _errors.remove(feature);
                                });
                                _focus[feature]!.requestFocus();
                              } else {
                                _save(
                                  feature,
                                  mode == IntegrationMode.off
                                      ? const AccountIntegrationChoice.off()
                                      : const AccountIntegrationChoice.homeserver(),
                                );
                              }
                            },
                    ),
                ],
              ),
              if (editingCustom && gif && widget.gifConfiguration != null)
                GifSetupSettings(
                  key: ObjectKey(widget.gifConfiguration),
                  account: registry.matrixUserId,
                  configuration: widget.gifConfiguration!,
                  platform: widget.gifPlatform,
                  isCurrent: () => mounted && _current,
                  enabled: !busy,
                  onSaved: (_) => _save(
                    feature,
                    const AccountIntegrationChoice.gifCustom(),
                  ),
                ),
              if (editingCustom &&
                  (!gif || widget.gifConfiguration == null)) ...[
                const SizedBox(height: 16),
                TextField(
                  key: ValueKey('${feature.name}-url'),
                  controller: _controllers[feature],
                  focusNode: _focus[feature],
                  enabled: _current && !busy,
                  keyboardType: TextInputType.url,
                  autocorrect: false,
                  enableSuggestions: false,
                  onChanged: (_) => setState(() {
                    _errors.remove(feature);
                  }),
                  onSubmitted: (_) => _saveCustom(feature),
                  decoration: InputDecoration(
                    labelText: gif
                        ? OptionalServicesStrings.optionalServicesCustomGifUrl
                        : OptionalServicesStrings
                              .optionalServicesCustomPreviewUrl,
                    hintText:
                        'https://services.example.org/${gif ? 'gif' : 'preview'}',
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  OptionalServicesStrings.optionalServicesValidationHelp,
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                const SizedBox(height: 8),
                Align(
                  alignment: Alignment.centerLeft,
                  child: FilledButton(
                    key: ValueKey('${feature.name}-save'),
                    onPressed: !_current || busy
                        ? null
                        : () => _saveCustom(feature),
                    child: Text(
                      OptionalServicesStrings.optionalServicesSaveUrl,
                    ),
                  ),
                ),
              ],
              if (_errors[feature] case final error?)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Semantics(
                    liveRegion: true,
                    child: Text(
                      error,
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                  ),
                ),
              const SizedBox(height: 16),
              Text(
                OptionalServicesStrings.optionalServicesDestination,
                style: Theme.of(context).textTheme.bodySmall,
              ),
              SelectableText(
                selection.endpoint?.toString() ??
                    OptionalServicesStrings.optionalServicesNone,
              ),
              const SizedBox(height: 8),
              Text(
                OptionalServicesStrings.optionalServicesSource,
                style: Theme.of(context).textTheme.bodySmall,
              ),
              Text(
                choice.mode == IntegrationMode.homeserver
                    ? '${selection.endpoint != null || registry.observedStateFor(feature) == ServiceDiscoveryState.available ? OptionalServicesStrings.optionalServicesAdvertised : OptionalServicesStrings.optionalServicesHomeserver}: ${registry.authority?.serverName ?? registry.matrixUserId}'
                    : choice.mode == IntegrationMode.custom
                    ? OptionalServicesStrings.optionalServicesCustomSource
                    : OptionalServicesStrings.optionalServicesUserChoice,
              ),
            ],
          ),
        ),
        if (!editingCustom &&
            choice.mode == IntegrationMode.homeserver &&
            selection.endpoint == null)
          _discoveryPanel(feature),
        if (!gif) const _DirectPreviewFallbackSettings(),
      ],
    );
    return Layout.desktop
        ? section
        : Padding(
            padding: const EdgeInsets.only(bottom: 16),
            child: MobileSectionCard(child: section),
          );
  }

  Widget _discoveryPanel(OptionalIntegration feature) {
    final unsupported = !registry.discoverySupported;
    final observed = registry.observedStateFor(feature);
    final loading = observed == ServiceDiscoveryState.loading;
    final advertised = observed == ServiceDiscoveryState.available;
    final missing = observed == ServiceDiscoveryState.absent;
    return SettingsStatePanel(
      icon: loading ? Icons.hourglass_top : Icons.info_outline,
      title: unsupported
          ? OptionalServicesStrings.optionalServicesInactive
          : loading
          ? OptionalServicesStrings.optionalServicesLoadingTitle
          : advertised
          ? OptionalServicesStrings.optionalServicesRevalidated
          : missing
          ? OptionalServicesStrings.optionalServicesMissingTitle
          : OptionalServicesStrings.optionalServicesFailureTitle,
      description: unsupported
          ? OptionalServicesStrings.optionalServicesInactiveDetail
          : loading
          ? OptionalServicesStrings.optionalServicesLoadingDetail
          : advertised
          ? OptionalServicesStrings.optionalServicesRevalidatedDetail
          : missing
          ? OptionalServicesStrings.optionalServicesMissingDetail
          : OptionalServicesStrings.optionalServicesFailureDetail,
      action: loading
          ? null
          : Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                if (!unsupported && !missing && !advertised)
                  TextButton(
                    onPressed: _refreshing || !_current ? null : _refresh,
                    child: Text(OptionalServicesStrings.optionalServicesRetry),
                  ),
                TextButton(
                  onPressed: !_current || _saving.contains(feature)
                      ? null
                      : () {
                          setState(() {
                            _custom[feature] = true;
                          });
                          _focus[feature]!.requestFocus();
                        },
                  child: Text(OptionalServicesStrings.optionalServicesSetUp),
                ),
              ],
            ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!_current) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SettingsStatePanel(
            icon: Icons.info_outline,
            title: OptionalServicesStrings.optionalServicesAccountUnavailable,
            description: OptionalServicesStrings
                .optionalServicesAccountUnavailableDetail,
          ),
          const _DirectPreviewFallbackSettings(),
        ],
      );
    }
    final legacy = registry.settings;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: Text(OptionalServicesStrings.optionalServicesScope),
        ),
        SettingsStatePanel(
          icon: Icons.info_outline,
          title: OptionalServicesStrings.optionalServicesNotActive,
          description: OptionalServicesStrings.optionalServicesNotActiveDetail,
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 20),
          child: SelectableText(registry.matrixUserId),
        ),
        for (final feature in OptionalIntegration.values) _section(feature),
        if (legacy.retainedLegacyGifRelay != null ||
            legacy.hasRetainedLegacyGifKey)
          SettingsControlRow(
            title: OptionalServicesStrings.optionalServicesLegacyTitle,
            searchAnchorId: 'optional-services-legacy',
            description: OptionalServicesStrings.optionalServicesLegacyDetail,
            child: Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                onPressed: _saving.contains(OptionalIntegration.gif)
                    ? null
                    : _reviewLegacy,
                child: Text(
                  OptionalServicesStrings.optionalServicesLegacyReview,
                ),
              ),
            ),
          ),
        SettingsControlRow(
          title: OptionalServicesStrings.optionalServicesKeySetup,
          description: OptionalServicesStrings.optionalServicesKeySetupDetail,
        ),
      ],
    );
  }
}

class _DirectPreviewFallbackSettings extends StatelessWidget {
  const _DirectPreviewFallbackSettings();

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      StringPreferenceOptionsPicker(
        preference: preferences.directUrlPreviewFallbackMode,
        title: OptionalServicesStrings.optionalServicesPrivacy,
        description: OptionalServicesStrings.optionalServicesPrivacyDetail,
        options: const [
          Preferences.directUrlPreviewFallbackOff,
          Preferences.directUrlPreviewFallbackUnencryptedOnly,
          Preferences.directUrlPreviewFallbackAllChats,
        ],
        optionLabelBuilder: _directPreviewFallbackModeLabel,
      ),
      SettingsControlRow(
        title: OptionalServicesStrings.optionalServicesPrivacyMoreInfo,
        child: Align(
          alignment: Alignment.centerLeft,
          child: TextButton(
            onPressed: () => _showDirectPreviewFallbackInfo(context),
            child: Text(
              OptionalServicesStrings.optionalServicesPrivacyMoreInfo,
            ),
          ),
        ),
      ),
    ],
  );

  String _directPreviewFallbackModeLabel(String mode) => switch (mode) {
    Preferences.directUrlPreviewFallbackOff =>
      OptionalServicesStrings.optionalServicesPrivacyOff,
    Preferences.directUrlPreviewFallbackUnencryptedOnly =>
      OptionalServicesStrings.optionalServicesPrivacyUnencryptedOnly,
    Preferences.directUrlPreviewFallbackAllChats =>
      OptionalServicesStrings.optionalServicesPrivacyAllChats,
    _ => OptionalServicesStrings.optionalServicesPrivacyOff,
  };

  Future<void> _showDirectPreviewFallbackInfo(BuildContext context) =>
      AdaptiveDialog.show<void>(
        context,
        title: OptionalServicesStrings.optionalServicesPrivacyMoreInfo,
        builder: (dialogContext) => Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(OptionalServicesStrings.optionalServicesPrivacyMoreInfoDetail),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(),
                child: Text(OptionalServicesStrings.optionalServicesClose),
              ),
            ),
          ],
        ),
      );
}
