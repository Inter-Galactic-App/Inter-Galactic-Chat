import 'dart:async';

import 'package:flutter/material.dart';
import 'package:intergalactic/client/client.dart';
import 'package:intergalactic/client/components/gif/gif_account_runtime.dart';
import 'package:intergalactic/client/components/user_presence/user_presence_component.dart';
import 'package:intergalactic/client/matrix/matrix_client.dart';
import 'package:intergalactic/config/gif_api_key_store.dart';
import 'package:intergalactic/config/layout_config.dart';
import 'package:intergalactic/config/platform_utils.dart';
import 'package:intergalactic/config/preferences/preference.dart';
import 'package:intergalactic/main.dart';
import 'package:intergalactic/ui/navigation/adaptive_dialog.dart';
import 'package:intergalactic/ui/pages/settings/categories/account/settings_category_account.dart';
import 'package:intergalactic/ui/pages/settings/categories/account/preferences/preferences_dm_lock.dart';
import 'package:intergalactic/ui/pages/settings/categories/app/boolean_toggle.dart';
import 'package:intergalactic/ui/pages/settings/categories/app/setting_row.dart';
import 'package:intergalactic/ui/pages/settings/settings_account_scope.dart';
import 'package:intergalactic/ui/pages/settings/app_settings_page.dart';
import 'package:intergalactic/ui/pages/settings/categories/help/settings_category_help.dart';
import 'package:intergalactic/ui/pages/settings/settings_navigation.dart';
import 'package:intergalactic/ui/pages/setup/menus/check_for_updates.dart';
import 'package:intergalactic/utils/error_utils.dart';
import 'package:intergalactic/utils/update_checker.dart';
import 'package:intl/intl.dart';
import 'package:tiamat/tiamat.dart' as tiamat;

class GeneralSettingsPage extends StatefulWidget {
  const GeneralSettingsPage({super.key, this.mobileForTesting});

  @visibleForTesting
  final bool? mobileForTesting;

  @override
  State<GeneralSettingsPage> createState() => GeneralSettingsPageState();
}

enum _MediaPreviewMode { none, privateOnly, all }

String _toggleSemanticAction(bool value) => value ? 'Turn off' : 'Turn on';

class GeneralSettingsPageState extends State<GeneralSettingsPage> {
  StreamSubscription<String?>? _gifKeySubscription;
  StreamSubscription<String?>? _gifRelaySubscription;
  StreamSubscription<bool>? _gifSearchEnabledSubscription;
  StreamSubscription<bool>? _gifPlaybackSubscription;
  StreamSubscription<void>? _gifRuntimeSubscription;
  StreamSubscription<int>? _gifStoreSubscription;
  GifAccountRuntime? _gifRuntime;
  bool _gifChoicePending = false;
  int _gifContextRevision = 0;

  Client? _selectedClient;
  bool _publicReadReceipts = true;
  bool _typingIndicator = true;

  String get labelUpdatesTitle => Intl.message(
    "Check for Updates",
    desc: "Header for app update settings",
    name: "labelUpdatesTitle",
  );

  String get labelMediaSettings => Intl.message(
    "Media",
    desc: "Header for media settings",
    name: "labelMediaSettings",
  );

  String get labelGifSearchToggleV2 => Intl.message(
    "GIF search",
    desc: "Label for the toggle for enabling and disabling GIF search",
    name: "labelGifSearchToggleV2",
  );

  String get labelGifSearchApiKeyDescriptionV2 => Intl.message(
    "Live search and previews contact KLIPY directly after consent. Shared messages retain provider links, not Matrix copies. For more info see FAQ.",
    desc:
        "Explains direct-provider GIF consent and inactive previous relay setup",
    name: "labelGifSearchApiKeyDescriptionV2",
  );

  String get labelGifSearchApiKeyDescription =>
      labelGifSearchApiKeyDescriptionV2;

  String get labelGifPlaybackToggle => Intl.message(
    "Enable GIF playback",
    desc: "Label for independent direct-provider timeline GIF playback consent",
    name: "labelGifPlaybackToggle",
  );

  String get labelGifPlaybackDescription => Intl.message(
    "GIFs automatically play in timeline. This contacts KLIPY directly and may disclose your network address and viewing time. Room encryption does not hide this request.",
    desc: "Privacy implications of direct-provider timeline GIF playback",
    name: "labelGifPlaybackDescription",
  );

  String get labelUrlPreviewInEncryptedChatTitle => Intl.message(
    "URL previews in encrypted chats",
    desc:
        "Label for the toggle for enabling and disabling URL previews in encrypted chats",
    name: "labelUrlPreviewInEncryptedChatTitle",
  );

  String get labelUrlPreviewInEncryptedChatDescription => Intl.message(
    "Ask before first use on new installs. When enabled, encrypted-chat URLs may be sent to your homeserver or configured preview service for preview fetching.",
    desc:
        "Description for the toggle for enabling and disabling URL previews in encrypted chats",
    name: "labelUrlPreviewInEncryptedChatDescription",
  );

  String get labelAdditionalUrlPreviewPrivacy => Intl.message(
    'Additional URL preview privacy',
    desc: 'Link from General media settings to direct preview fallback choices',
    name: 'labelAdditionalUrlPreviewPrivacy',
  );

  String get labelAdditionalUrlPreviewPrivacyDescription => Intl.message(
    'Choose direct preview fallback under Optional Services when your homeserver supports link previews.',
    desc: 'Explains where direct preview fallback choices are located',
    name: 'labelAdditionalUrlPreviewPrivacyDescription',
  );

  String get labelMediaPreviewsTitle => Intl.message(
    "Media previews",
    desc: "Label for the media preview picker",
    name: "labelMediaPreviewsTitle",
  );

  String get labelMediaPreviewsDescription => Intl.message(
    "Choose where images, videos, stickers, and URL previews can load automatically. URL previews may use your homeserver, an optional configured preview service, or a direct client fetch when supported.",
    desc: "Description for the media preview picker",
    name: "labelMediaPreviewsDescription",
  );

  String get labelRemovePhotoMetadataBeforeSendingTitle => Intl.message(
    "Remove photo metadata before sending",
    desc: "Label for the photo upload privacy setting",
    name: "labelRemovePhotoMetadataBeforeSendingTitle",
  );

  String get labelRemovePhotoMetadataBeforeSendingDescription => Intl.message(
    "For compatible photos, helps protect your privacy by removing details such as where a photo was taken. If Inter Galactic cannot safely prepare a photo, it sends the original unchanged. Turn this off to always send the original photo unchanged.",
    desc: "Explains the photo upload metadata privacy setting",
    name: "labelRemovePhotoMetadataBeforeSendingDescription",
  );

  String get labelAutoSaveStoriesTitle => Intl.message(
    "Auto-download story uploads",
    desc: "Label for automatically saving the user's uploaded stories locally",
    name: "labelAutoSaveStoriesTitle",
  );

  String get labelAutoSaveStoriesDescription => Intl.message(
    "When supported, save your uploaded photo stories to the device photo library after they post. On iPhone, this uses Photos instead of the Files picker.",
    desc: "Description for automatically saving uploaded story photos locally",
    name: "labelAutoSaveStoriesDescription",
  );

  String get labelAutoSaveCapturedMediaTitle => Intl.message(
    "Save camera captures to gallery",
    desc: "Label for automatically saving photos and videos taken in the app",
    name: "labelAutoSaveCapturedMediaTitle",
  );

  String get labelAutoSaveCapturedMediaDescription => Intl.message(
    "Photos and videos you take with the in-app camera are also saved to your device gallery. Applies to camera captures only, not to media you pick from your gallery.",
    desc:
        "Description for automatically saving photos and videos taken in the app",
    name: "labelAutoSaveCapturedMediaDescription",
  );

  String get labelStickerCompatibility => Intl.message(
    "Sticker compatibility",
    desc: "Header for the settings to enable sticker compatibility mode",
    name: "labelStickerCompatibility",
  );

  String get labelSettingsStickerCompatibilityExplanation => Intl.message(
    "Send stickers as image messages for Matrix clients that do not render m.sticker events correctly.",
    desc: "Explains what sticker compatibility mode does",
    name: "labelSettingsStickerCompatibilityExplanation",
  );

  String get labelDirectMessageLockTitle => Intl.message(
    "Direct Message Lock",
    desc: "Header for direct message lock settings",
    name: "labelDirectMessageLockTitle",
  );

  String get labelAppBehaviourTitle => Intl.message(
    "App Behavior",
    desc: "Header for the app behavior section in settings",
    name: "labelAppBehaviourTitle",
  );

  String get labelAskBeforeDeletingMessageToggle => Intl.message(
    "Ask before deleting messages",
    desc:
        "Label for the toggle for enabling and disabling message deletion confirmation",
    name: "labelAskBeforeDeletingMessageToggle",
  );

  String get labelAskBeforeDeletingMessageDescription => Intl.message(
    "Enables the pop-up asking for confirmation when deleting a message.",
    desc: "Label describing what asking before deleting messages means",
    name: "labelAskBeforeDeletingMessageDescription",
  );

  String get labelPublicReadReceiptsToggle => Intl.message(
    "Read receipts",
    desc:
        "Label for the toggle for enabling and disabling sending read receipts",
    name: "labelPublicReadReceiptsToggle",
  );

  String get labelPublicReadReceiptsDescription => Intl.message(
    "Let other room members know when you have read their messages.",
    desc:
        "Description for the toggle for enabling and disabling sending read receipts",
    name: "labelPublicReadReceiptsDescription",
  );

  String get labelTypingIndicatorsToggle => Intl.message(
    "Typing indicator",
    desc:
        "Label for the toggle for enabling and disabling sending typing indicator",
    name: "labelTypingIndicatorsToggle",
  );

  String get labelPublicTypingIndicatorDescription => Intl.message(
    "Let other room members know when you are typing a message.",
    desc:
        "Description for the toggle for enabling and disabling sending typing indicator",
    name: "labelPublicTypingIndicatorDescription",
  );

  String get labelMessageEffectsTitle => Intl.message(
    "Message effects",
    desc: "Header for the settings tile for message effects",
    name: "labelMessageEffectsTitle",
  );

  String get labelMessageEffectsDescription => Intl.message(
    "Messages can be sent with additional effects, such as confetti.",
    desc: "Label describing what message effects are",
    name: "labelMessageEffectsDescription",
  );

  String get labelAutomaticMessageEffectsTitle => Intl.message(
    "Automatic message effects",
    desc:
        "Header for the settings tile for automatic trigger-based message effects",
    name: "labelAutomaticMessageEffectsTitle",
  );

  String get labelAutomaticMessageEffectsDescription => Intl.message(
    "Send a matching effect when a normal message includes phrases like congratulations, pride, or snow day. Manual effects still work.",
    desc:
        "Label describing automatic trigger-based message effects and their manual effect boundary",
    name: "labelAutomaticMessageEffectsDescription",
  );

  String get labelOfflineDemoLoginToggle => Intl.message(
    "Show offline demo sign-in",
    desc:
        "Label for the setting that shows or hides the offline demo login button",
    name: "labelOfflineDemoLoginToggle",
  );

  String get labelOfflineDemoLoginDescription => Intl.message(
    "Adds a local demo account option to the login page for app review and walkthroughs. It does not connect to a homeserver.",
    desc:
        "Description for the setting that shows or hides the offline demo login button",
    name: "labelOfflineDemoLoginDescription",
  );

  String get labelWindowBehaviourTitle => Intl.message(
    "Window behavior",
    desc: "Header for window behavior settings",
    name: "labelWindowBehaviourTitle",
  );

  String get labelSettingsMinimizeOnCloseToggle => Intl.message(
    "Minimize on close",
    desc: "Label for the toggle to turn on and off minimize on close",
    name: "labelSettingsMinimizeOnCloseToggle",
  );

  String get labelSettingsMinimizeOnCloseExplanation => Intl.message(
    "When closing the window, the app will be minimized instead of exited.",
    desc: "Explains what the minimize on close setting does",
    name: "labelSettingsMinimizeOnCloseExplanation",
  );

  UserPresenceComponent? get _presenceComponent =>
      _selectedClient?.getComponent<UserPresenceComponent>();

  _MediaPreviewMode get _mediaPreviewMode {
    final privatePreviews = preferences.previewMediaInPrivateRooms.value;
    final publicPreviews = preferences.previewMediaInPublicRooms.value;

    if (!privatePreviews && !publicPreviews) {
      return _MediaPreviewMode.none;
    }

    if (publicPreviews) {
      return _MediaPreviewMode.all;
    }

    return _MediaPreviewMode.privateOnly;
  }

  bool get _accountGifContext => _selectedClient is MatrixClient;

  bool get _gifSearchEnabled => _accountGifContext
      ? preferences.gifSearchEnabled.value
      : preferences.gifSearchEnabled.value &&
            GifApiKeyStore.directSearchConsent;

  void _bindGifRuntime() {
    final selected = _selectedClient;
    final next = selected is MatrixClient
        ? clientManager?.gifRuntime(selected)
        : null;
    if (identical(next, _gifRuntime)) return;
    _gifContextRevision++;
    unawaited(_gifRuntimeSubscription?.cancel());
    _gifRuntime = next;
    _gifRuntimeSubscription = next?.changes.listen((_) {
      if (mounted && identical(next, _gifRuntime)) setState(() {});
    });
  }

  @override
  void initState() {
    super.initState();

    final initialClient = SettingsAccountController.resolvePreferredClient(
      clientManager,
    );
    if (initialClient != null) {
      _selectedClient = initialClient;
      _syncPresenceState();
    }
    _bindGifRuntime();

    _gifKeySubscription = GifApiKeyStore.onChanged.listen((_) {
      if (mounted) {
        setState(() {});
      }
    });
    _gifRelaySubscription = GifApiKeyStore.onRelayChanged.listen((_) {
      if (mounted) {
        setState(() {});
      }
    });
    _gifSearchEnabledSubscription = preferences.gifSearchEnabled.onChanged
        .listen((_) {
          if (mounted) {
            setState(() {});
          }
        });
    _gifPlaybackSubscription = preferences.gifPlaybackEnabled.onChanged.listen((
      _,
    ) {
      if (mounted) setState(() {});
    });
    _gifStoreSubscription = Preference.onStoreChanged.listen((_) {
      if (!mounted) return;
      _gifContextRevision++;
      _bindGifRuntime();
      setState(() {});
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final manager = clientManager;
    final scopedClient = manager == null
        ? null
        : SettingsAccountScope.selectedClientOf(context, manager);
    if (!identical(scopedClient, _selectedClient)) {
      _gifContextRevision++;
      _selectedClient = scopedClient;
      _syncPresenceState();
    }
    _bindGifRuntime();
  }

  @override
  void dispose() {
    _gifKeySubscription?.cancel();
    _gifRelaySubscription?.cancel();
    _gifSearchEnabledSubscription?.cancel();
    _gifPlaybackSubscription?.cancel();
    unawaited(_gifRuntimeSubscription?.cancel());
    unawaited(_gifStoreSubscription?.cancel());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        if (UpdateChecker.shouldCheckForUpdates)
          SettingsSection(
            title: labelUpdatesTitle,
            children: [CheckForUpdatesSettingWidget()],
          ),
        SettingsSection(
          title: labelMediaSettings,
          children: [
            _buildGifSearchSetting(),
            _buildGifPlaybackSetting(),
            if (_accountGifContext) _buildGiphyPlaybackSetting(),
            BooleanPreferenceToggle(
              preference: preferences.urlPreviewInE2EEChat,
              title: labelUrlPreviewInEncryptedChatTitle,
              description: labelUrlPreviewInEncryptedChatDescription,
              onChanged: (value) =>
                  preferences.applyUrlPreviewE2EEConsentChoice(allow: value),
            ),
            SettingsControlRow(
              title: labelAdditionalUrlPreviewPrivacy,
              description: labelAdditionalUrlPreviewPrivacyDescription,
              child: Align(
                alignment: Alignment.centerLeft,
                child: TextButton(
                  onPressed: () => SettingsNavigation.show(
                    context,
                    const AppSettingsPage(
                      initialTabId:
                          SettingsCategoryAccount.optionalServicesTabId,
                    ),
                  ),
                  child: Text(labelAdditionalUrlPreviewPrivacy),
                ),
              ),
            ),
            _buildMediaPreviewModePicker(),
            BooleanPreferenceToggle(
              preference: preferences.removePhotoMetadataBeforeSending,
              title: labelRemovePhotoMetadataBeforeSendingTitle,
              description: labelRemovePhotoMetadataBeforeSendingDescription,
            ),
            BooleanPreferenceToggle(
              preference: preferences.autoSaveUploadedStories,
              title: labelAutoSaveStoriesTitle,
              description: labelAutoSaveStoriesDescription,
            ),
            // Only Android and iOS have a device gallery to write into, so the
            // toggle would be inert everywhere else.
            if (PlatformUtils.isAndroid || PlatformUtils.isIOS)
              BooleanPreferenceToggle(
                preference: preferences.autoSaveCapturedMedia,
                title: labelAutoSaveCapturedMediaTitle,
                description: labelAutoSaveCapturedMediaDescription,
              ),
            BooleanPreferenceToggle(
              preference: preferences.stickerCompatibilityMode,
              title: labelStickerCompatibility,
              description: labelSettingsStickerCompatibilityExplanation,
            ),
            if (Layout.mobile) ...[
              tiamat.Seperator(),
              BooleanPreferenceToggle(
                preference: preferences.autoRotateImages,
                title: "Rotate images",
                description:
                    "When showing images in fullscreen, automatically rotate the image to best fill the screen.",
              ),
              BooleanPreferenceToggle(
                preference: preferences.autoRotateVideos,
                title: "Rotate videos",
                description:
                    "When showing videos in fullscreen, automatically rotate the video to best fill the screen.",
              ),
            ],
          ],
        ),
        if (_selectedClient != null)
          SettingsSection(
            title: labelDirectMessageLockTitle,
            children: [
              DmLockPreferences(
                client: _selectedClient!,
                showPanel: false,
                key: ValueKey(
                  "general-dm-lock-preferences_${_selectedClient!.identifier}",
                ),
              ),
            ],
          ),
        SettingsSection(
          title: labelAppBehaviourTitle,
          showDivider: Layout.desktop,
          children: [
            BooleanPreferenceToggle(
              preference: preferences.askBeforeDeletingMessageEnabled,
              title: labelAskBeforeDeletingMessageToggle,
              description: labelAskBeforeDeletingMessageDescription,
            ),
            if (_presenceComponent != null) ...[
              _PresenceSwitchRow(
                title: labelPublicReadReceiptsToggle,
                description: labelPublicReadReceiptsDescription,
                value: _publicReadReceipts,
                onChanged: _setPublicReadReceipts,
              ),
              _PresenceSwitchRow(
                title: labelTypingIndicatorsToggle,
                description: labelPublicTypingIndicatorDescription,
                value: _typingIndicator,
                onChanged: _setTypingIndicator,
              ),
            ],
            BooleanPreferenceToggle(
              preference: preferences.autoFocusMessageTextBox,
              title: "Autofocus message input",
              description:
                  "Automatically focus on the message input text field when opening a chat.",
            ),
            if (widget.mobileForTesting ??
                (PlatformUtils.isAndroid || PlatformUtils.isIOS))
              BooleanPreferenceToggle(
                preference: preferences.composerBracketTyping,
                title: 'Auto-close brackets',
              ),
            BooleanPreferenceToggle(
              preference: preferences.automaticallyOpenSpace,
              title: "Always open space",
              description:
                  "When navigating to a room from outside of a space, also open the space the room is in, if any.",
            ),
            BooleanPreferenceToggle(
              preference: preferences.messageEffectsEnabled,
              title: labelMessageEffectsTitle,
              description: labelMessageEffectsDescription,
            ),
            BooleanPreferenceToggle(
              preference: preferences.automaticMessageEffectsEnabled,
              title: labelAutomaticMessageEffectsTitle,
              description: labelAutomaticMessageEffectsDescription,
            ),
            BooleanPreferenceToggle(
              preference: preferences.offlineDemoLoginEnabled,
              title: labelOfflineDemoLoginToggle,
              description: labelOfflineDemoLoginDescription,
            ),
          ],
        ),
        if (Layout.desktop)
          SettingsSection(
            title: labelWindowBehaviourTitle,
            showDivider: false,
            children: [
              BooleanPreferenceToggle(
                preference: preferences.minimizeOnClose,
                title: labelSettingsMinimizeOnCloseToggle,
                description: labelSettingsMinimizeOnCloseExplanation,
              ),
            ],
          ),
      ],
    );
  }

  SettingsControlRow _buildGifSearchSetting() {
    return _buildGifToggle(
      title: _accountGifContext ? 'Show GIF search' : labelGifSearchToggleV2,
      description: _accountGifContext
          ? 'Shows GIF search in the picker. The selected provider and destination require consent before use.'
          : "$labelGifSearchApiKeyDescriptionV2 ${GifApiKeyStore.providerStatusLabel}.",
      value: _gifSearchEnabled,
      onChanged: _handleGifSearchToggle,
      enabled: !_accountGifContext || _gifRuntime?.isCurrent == true,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (_accountGifContext)
            TextButton(
              onPressed: _gifChoicePending ? null : _checkAccountGifSearchSetup,
              child: const Text('Check GIF search setup'),
            ),
          TextButton.icon(
            icon: const Icon(Icons.privacy_tip_outlined),
            label: const Text('FAQ: Privacy'),
            onPressed: () => SettingsNavigation.show(
              context,
              const AppSettingsPage(
                initialTabId: SettingsCategoryHelp.tabIdFaq,
              ),
            ),
          ),
        ],
      ),
    );
  }

  SettingsControlRow _buildGifPlaybackSetting() => _buildGifToggle(
    title: labelGifPlaybackToggle,
    description: labelGifPlaybackDescription,
    value: _accountGifContext
        ? _gifRuntime?.canAutoplayKlipy == true
        : preferences.gifPlaybackEnabled.value,
    onChanged: _handleGifPlaybackToggle,
    enabled: !_accountGifContext || _gifRuntime?.isCurrent == true,
  );

  SettingsControlRow _buildGiphyPlaybackSetting() => _buildGifToggle(
    title: 'Automatically play GIPHY GIFs',
    description:
        'Uses this account’s eligible GIPHY configuration to look up shared GIFs and load media. This includes a random provider identifier and visibility reports. Without configuration, a link and setup prompt remain. Playback is separate from GIF search.',
    value: _gifRuntime?.canAutoplayGiphy == true,
    onChanged: _handleGiphyPlaybackToggle,
    enabled: _gifRuntime?.isCurrent == true,
  );

  SettingsControlRow _buildGifToggle({
    required String title,
    required String description,
    required bool value,
    required Future<void> Function(bool) onChanged,
    Widget? child,
    bool enabled = true,
  }) {
    final interactive = enabled && !_gifChoicePending;
    return SettingsControlRow(
      title: title,
      description: description,
      semanticValue: settingsToggleStateLabel(value),
      toggled: value,
      enabled: interactive,
      semanticOnTapHint: _toggleSemanticAction(value),
      onActivate: interactive ? () => onChanged(!value) : null,
      trailing: Padding(
        padding: const EdgeInsets.fromLTRB(0, 0, 4, 0),
        child: SettingsSwitchStateLabel(
          value: value,
          child: ExcludeFocus(
            child: tiamat.Switch(
              state: value,
              onChanged: interactive ? onChanged : null,
            ),
          ),
        ),
      ),
      child: child,
    );
  }

  SettingsControlRow _buildMediaPreviewModePicker() {
    return SettingsControlRow(
      title: labelMediaPreviewsTitle,
      description: labelMediaPreviewsDescription,
      trailing: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 260, minWidth: 180),
        child: tiamat.DropdownSelector<_MediaPreviewMode>(
          color: ColorScheme.of(context).surfaceContainer,
          items: _MediaPreviewMode.values,
          itemBuilder: (item) {
            return tiamat.Text.label(_mediaPreviewModeLabel(item));
          },
          onItemSelected: _setMediaPreviewMode,
          value: _mediaPreviewMode,
        ),
      ),
    );
  }

  String _mediaPreviewModeLabel(_MediaPreviewMode mode) {
    return switch (mode) {
      _MediaPreviewMode.none => "None",
      _MediaPreviewMode.privateOnly => "Private chats only",
      _MediaPreviewMode.all => "All chats",
    };
  }

  Future<void> _setMediaPreviewMode(_MediaPreviewMode? mode) async {
    if (mode == null) {
      return;
    }

    switch (mode) {
      case _MediaPreviewMode.none:
        await preferences.previewMediaInPrivateRooms.set(false);
        await preferences.previewMediaInPublicRooms.set(false);
        break;
      case _MediaPreviewMode.privateOnly:
        await preferences.previewMediaInPrivateRooms.set(true);
        await preferences.previewMediaInPublicRooms.set(false);
        break;
      case _MediaPreviewMode.all:
        await preferences.previewMediaInPrivateRooms.set(true);
        await preferences.previewMediaInPublicRooms.set(true);
        break;
    }

    if (mounted) {
      setState(() {});
    }
  }

  Future<void> _handleGifSearchToggle(bool value) => _accountGifContext
      ? _applyAccountGifSearchAvailability(value)
      : _applyGifChoice(value, playback: false);

  Future<void> _handleGifPlaybackToggle(bool value) => _accountGifContext
      ? _applyAccountGifPlaybackChoice(value, giphy: false)
      : _applyGifChoice(value, playback: true);

  Future<void> _handleGiphyPlaybackToggle(bool value) =>
      _applyAccountGifPlaybackChoice(value, giphy: true);

  Future<void> _checkAccountGifSearchSetup() async {
    final runtime = _gifRuntime;
    if (_gifChoicePending || runtime == null || !runtime.isCurrent) return;
    final client = _selectedClient;
    final incarnation = Preference.storeIncarnation;
    final revision = _gifContextRevision;
    bool current() =>
        mounted &&
        identical(client, _selectedClient) &&
        identical(runtime, _gifRuntime) &&
        runtime.isCurrent &&
        revision == _gifContextRevision &&
        incarnation == Preference.storeIncarnation;
    setState(() => _gifChoicePending = true);
    try {
      final source = await runtime.prepare(forSearchConsent: true);
      if (!current()) return;
      final proposal = runtime.consentFor(source);
      final allowed = runtime.hasSearchConsent(proposal);
      final sourceLabel = switch (proposal.source) {
        'homeserver-direct' => 'Homeserver',
        'personal' => 'Personal configuration',
        'relay' => 'Relay',
        'app' => 'App configuration',
        _ => 'Unknown source',
      };
      await AdaptiveDialog.show<void>(
        Navigator.of(context).context,
        title: 'GIF search setup',
        builder: (_) => Text(
          '${proposal.providerLabel} · $sourceLabel: '
          '${allowed ? 'allowed' : 'consent required'} for this account. '
          'GIF search is ${preferences.gifSearchEnabled.value ? 'on' : 'off'} on this device.',
        ),
      );
    } catch (_) {
      if (current()) {
        await AdaptiveDialog.show<void>(
          Navigator.of(context).context,
          title: 'GIF search unavailable',
          builder: (_) => const Text(
            'Review this account’s GIF configuration in Optional Services and try again.',
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _gifChoicePending = false);
    }
  }

  Future<void> _applyAccountGifSearchAvailability(bool value) async {
    final runtime = _gifRuntime;
    if (_gifChoicePending || runtime == null || !runtime.isCurrent) return;
    final client = _selectedClient;
    final incarnation = Preference.storeIncarnation;
    final revision = _gifContextRevision;
    bool current() =>
        mounted &&
        identical(client, _selectedClient) &&
        identical(runtime, _gifRuntime) &&
        runtime.isCurrent &&
        revision == _gifContextRevision &&
        incarnation == Preference.storeIncarnation;
    setState(() => _gifChoicePending = true);
    try {
      if (!current()) return;
      if (value) {
        final source = await runtime.prepare(forSearchConsent: true);
        if (!current()) return;
        final proposal = runtime.consentFor(source);
        if (!runtime.hasSearchConsent(proposal)) {
          final generation = runtime.generation;
          final agreed = await AdaptiveDialog.confirmation(
            Navigator.of(context).context,
            title: 'Allow ${proposal.providerLabel} GIF search?',
            prompt:
                'For this account, ${proposal.delivery} GIF requests use '
                '${proposal.providerLabel} through ${proposal.operator}. '
                'Trending, searches, previews and reports may disclose your '
                'network address, search text and selections. Reporting uses '
                'a random provider identifier. Room encryption does not hide '
                'these requests. Recipient playback is a separate choice.',
            confirmationText: 'Allow this source',
            cancelText: 'Not now',
          );
          if (agreed != true || !current() || runtime.generation != generation)
            return;
          await proposal.grant();
          if (!current() || !runtime.hasSearchConsent(proposal)) return;
        }
      }
      await ErrorUtils.tryRun(context, () async {
        if (current()) await preferences.gifSearchEnabled.set(value);
      });
    } catch (_) {
      if (current()) {
        await AdaptiveDialog.show<void>(
          Navigator.of(context).context,
          title: 'GIF search unavailable',
          builder: (_) => const Text(
            'Review this account’s GIF configuration in Optional Services and try again.',
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _gifChoicePending = false);
    }
  }

  Future<void> _applyAccountGifPlaybackChoice(
    bool value, {
    required bool giphy,
  }) async {
    final runtime = _gifRuntime;
    if (_gifChoicePending || runtime == null || !runtime.isCurrent) return;
    final client = _selectedClient;
    final incarnation = Preference.storeIncarnation;
    final revision = _gifContextRevision;
    bool current() =>
        mounted &&
        identical(client, _selectedClient) &&
        identical(runtime, _gifRuntime) &&
        runtime.isCurrent &&
        revision == _gifContextRevision &&
        incarnation == Preference.storeIncarnation;
    setState(() => _gifChoicePending = true);
    try {
      if (!current()) return;
      if (!value) {
        // Revoke this account/provider only; the old Klipy master may still
        // serve another account's independently granted playback consent.
        if (giphy) {
          await runtime.revokeGiphyPlaybackConsent();
        } else {
          await runtime.grantKlipyPlaybackConsent(enabled: false);
        }
        return;
      }
      GifConsentProposal? proposal;
      if (giphy) {
        proposal = await runtime.playbackConsentProposal();
        if (!current()) return;
        if (proposal == null) {
          await AdaptiveDialog.show<void>(
            Navigator.of(context).context,
            title: 'Configure GIPHY playback',
            builder: (dialogContext) => Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Add an eligible GIPHY configuration for this account in Optional Services. Until then, shared GIPHY cards keep their link and setup prompt.',
                ),
                TextButton(
                  onPressed: () => Navigator.of(dialogContext).pop(),
                  child: const Text('Close'),
                ),
              ],
            ),
          );
          return;
        }
      }
      final generation = runtime.generation;
      final prompt = proposal == null
          ? labelGifPlaybackDescription
          : 'For this account, ${proposal.source} configuration from ${proposal.operator} will contact GIPHY at api.giphy.com for GIF identifier lookups, its media servers for playback, and giphy-analytics.giphy.com for analytics. This creates a random provider identifier and reports visible GIFs and clicks. GIPHY may receive your network address and viewing time. Room encryption does not hide these requests. This does not enable GIF search.';
      final agreed = await AdaptiveDialog.confirmation(
        Navigator.of(context).context,
        title: giphy
            ? 'Automatically play GIPHY GIFs?'
            : 'Enable GIF playback?',
        prompt: prompt,
        confirmationText: 'Enable playback',
        cancelText: 'Not now',
      );
      if (agreed != true || !current() || runtime.generation != generation)
        return;
      if (giphy) {
        await proposal!.grant();
      } else {
        await runtime.grantKlipyPlaybackConsent(enabled: true);
        if (!current() || !runtime.hasKlipyPlaybackConsent) return;
        if (!preferences.gifPlaybackEnabled.value) {
          await preferences.gifPlaybackEnabled.set(true);
        }
      }
    } catch (_) {
      if (current()) {
        await AdaptiveDialog.show<void>(
          Navigator.of(context).context,
          title: 'GIF playback unavailable',
          builder: (_) => const Text(
            'The playback choice could not be saved. Review this account’s configuration and try again.',
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _gifChoicePending = false);
    }
  }

  Future<void> _applyGifChoice(bool value, {required bool playback}) async {
    if (_gifChoicePending) return;
    final client = _selectedClient;
    final incarnation = Preference.storeIncarnation;
    final contextRevision = _gifContextRevision;
    bool stillCurrent() =>
        mounted &&
        identical(client, _selectedClient) &&
        contextRevision == _gifContextRevision &&
        incarnation == Preference.storeIncarnation;
    setState(() => _gifChoicePending = true);
    try {
      await ErrorUtils.tryRun(context, () async {
        if (value) {
          final agreed = playback
              ? await AdaptiveDialog.confirmation(
                  Navigator.of(context).context,
                  title: 'Enable GIF playback?',
                  prompt: labelGifPlaybackDescription,
                  confirmationText: 'Enable playback',
                  cancelText: 'Not now',
                )
              : await _confirmGifSearchConsent();
          if (agreed != true || !stillCurrent()) return;
        }
        if (!stillCurrent()) return;
        if (playback) {
          await preferences.gifPlaybackEnabled.set(value);
        } else {
          await GifApiKeyStore.setDirectSearchConsent(value);
          if (stillCurrent()) await preferences.gifSearchEnabled.set(value);
        }
      });
    } finally {
      if (mounted) setState(() => _gifChoicePending = false);
    }
  }

  Future<bool?> _confirmGifSearchConsent() => AdaptiveDialog.confirmation(
    Navigator.of(context).context,
    title: 'Allow direct KLIPY search?',
    prompt:
        'Searches, previews and share reports will contact KLIPY directly. '
        'KLIPY may receive your network address, search text and selection. '
        'Room encryption does not hide these requests. Recipients choose separately '
        'whether to load a shared GIF. Previous relay settings and keys remain '
        'stored but inactive and are not reused.',
    confirmationText: 'Save direct-search consent',
    cancelText: 'Not now',
  );

  Future<void> _setPublicReadReceipts(bool value) async {
    final presenceComponent = _presenceComponent;
    if (presenceComponent == null) {
      return;
    }

    setState(() {
      _publicReadReceipts = value;
    });

    await ErrorUtils.tryRun(context, () async {
      await presenceComponent.setUsePublicReadReceipts(value);
    });

    if (mounted && identical(presenceComponent, _presenceComponent)) {
      setState(() {
        _publicReadReceipts = presenceComponent.usePublicReadReceipts;
      });
    }
  }

  Future<void> _setTypingIndicator(bool value) async {
    final presenceComponent = _presenceComponent;
    if (presenceComponent == null) {
      return;
    }

    setState(() {
      _typingIndicator = value;
    });

    await ErrorUtils.tryRun(context, () async {
      await presenceComponent.setTypingIndicatorEnabled(value);
    });

    if (mounted && identical(presenceComponent, _presenceComponent)) {
      setState(() {
        _typingIndicator = presenceComponent.typingIndicatorEnabled;
      });
    }
  }

  void _syncPresenceState() {
    final presenceComponent = _presenceComponent;
    _publicReadReceipts = presenceComponent?.usePublicReadReceipts ?? true;
    _typingIndicator = presenceComponent?.typingIndicatorEnabled ?? true;
  }
}

class _PresenceSwitchRow extends StatelessWidget {
  const _PresenceSwitchRow({
    required this.title,
    required this.description,
    required this.value,
    required this.onChanged,
  });

  final String title;
  final String description;
  final bool value;
  final Future<void> Function(bool value) onChanged;

  @override
  Widget build(BuildContext context) {
    return SettingsControlRow(
      title: title,
      description: description,
      semanticValue: settingsToggleStateLabel(value),
      semanticOnTapHint: _toggleSemanticAction(value),
      toggled: value,
      onActivate: () => onChanged(!value),
      excludeChildSemantics: true,
      trailing: Padding(
        padding: const EdgeInsets.fromLTRB(0, 0, 4, 0),
        child: SettingsSwitchStateLabel(
          value: value,
          child: ExcludeFocus(
            child: tiamat.Switch(state: value, onChanged: onChanged),
          ),
        ),
      ),
    );
  }
}
