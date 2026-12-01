import 'package:flutter/material.dart';
import 'package:intergalactic/client/client_manager.dart';
import 'package:intergalactic/config/build_config.dart';
import 'package:intergalactic/ui/pages/settings/categories/account/optional_services/optional_services_settings_tab.dart';
import 'package:intergalactic/ui/pages/settings/categories/account/optional_services/optional_services_strings.dart';
import 'package:intergalactic/ui/pages/settings/categories/account/settings_category_account.dart';
import 'package:intergalactic/ui/pages/settings/categories/app/activity_settings_page.dart';
import 'package:intergalactic/ui/pages/settings/categories/app/settings_category_app.dart';
import 'package:intergalactic/ui/pages/settings/categories/discover/discover_settings_page.dart';
import 'package:intergalactic/ui/pages/settings/settings_category.dart';
import 'package:intergalactic/ui/pages/settings/settings_tab.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

class SettingsCategoryDiscover implements SettingsCategory {
  SettingsCategoryDiscover({this.includeAccountTabs = true});

  static const tabIdDiscover = 'discover.server';
  static bool get supportsActivity =>
      !BuildConfig.MOBILE || BuildConfig.IOS || BuildConfig.ANDROID;

  final bool includeAccountTabs;

  String get labelSettingsCategoryDiscover => Intl.message(
    'Discover',
    name: 'labelSettingsCategoryDiscover',
    desc: 'Label for the Discover settings category',
  );

  @override
  String get title => labelSettingsCategoryDiscover;

  @override
  List<SettingsTab> get tabs => [
    if (includeAccountTabs)
      SettingsTab(
        id: tabIdDiscover,
        label: labelSettingsCategoryDiscover,
        icon: Icons.travel_explore_outlined,
        searchKeywords: const [
          'discover',
          'server discovery',
          'room directory',
          'public rooms',
          'public spaces',
          'homeserver',
          'join rooms',
          'join spaces',
        ],
        searchEntries: const [
          SettingsSearchEntry(
            title: 'Discover rooms and spaces',
            section: 'Discover',
            keywords: [
              'server discovery',
              'room directory',
              'public rooms',
              'public spaces',
              'homeserver',
            ],
          ),
        ],
        pageBuilder: (context) => const DiscoverSettingsPage(),
      ),
    if (includeAccountTabs)
      SettingsTab(
        id: SettingsCategoryAccount.optionalServicesTabId,
        label: OptionalServicesStrings.optionalServicesTitle,
        icon: Icons.hub_outlined,
        searchKeywords: const [
          'optional services',
          'homeserver services',
          'integrations',
          'gif relay',
          'klipy',
          'url previews',
        ],
        searchEntries: const [
          SettingsSearchEntry(
            title: 'GIF relay',
            section: 'Optional Services',
            anchorId: 'optional-services-gif',
            keywords: ['gif search', 'custom gif', 'homeserver gif'],
          ),
          SettingsSearchEntry(
            title: 'Optional link-preview service',
            section: 'Optional Services',
            anchorId: 'optional-services-preview',
            keywords: ['url preview', 'custom preview', 'preview service'],
          ),
          SettingsSearchEntry(
            title: 'Direct preview fallback',
            section: 'Optional Services',
            anchorId: 'optional-services-preview',
            keywords: [
              'url preview privacy',
              'encrypted chat preview',
              'unencrypted chat preview',
              'direct fetch',
              'direct preview',
            ],
          ),
          SettingsSearchEntry(
            title: 'Older setup',
            section: 'Optional Services',
            anchorId: 'optional-services-legacy',
            keywords: ['legacy relay', 'saved relay', 'older setup'],
          ),
        ],
        pageBuilder: (context) => OptionalServicesSettingsTab(
          clientManager: Provider.of<ClientManager>(context),
        ),
      ),
    if (supportsActivity)
      SettingsTab(
        id: SettingsCategoryApp.tabIdActivity,
        label: SettingsCategoryApp().labelSettingsAppActivity,
        icon: Icons.music_note,
        searchKeywords: const [
          'presence',
          'status',
          'spotify',
          'steam',
          'game',
          'local media',
        ],
        searchEntries: const [
          SettingsSearchEntry(
            title: 'Spotify connection',
            section: 'Connections',
            keywords: ['spotify', 'music', 'presence'],
          ),
          SettingsSearchEntry(
            title: 'Steam connection',
            section: 'Connections',
            keywords: ['steam', 'game', 'games', 'presence'],
          ),
          SettingsSearchEntry(
            title: 'Playback controls',
            section: 'Activity Cards',
            keywords: ['local media', 'media controls'],
          ),
          SettingsSearchEntry(
            title: 'Publish to status',
            section: 'Activity Cards',
            keywords: ['status', 'presence'],
          ),
          SettingsSearchEntry(
            title: 'Show activity locally',
            section: 'Activity Privacy',
            keywords: ['privacy', 'presence'],
          ),
          SettingsSearchEntry(
            title: 'Hide current activity',
            section: 'Activity Privacy',
            keywords: ['privacy', 'presence'],
          ),
          SettingsSearchEntry(
            title: 'Demo activity',
            section: 'Activity Developer Tools',
            keywords: ['developer', 'debug', 'mock activity'],
          ),
        ],
        pageBuilder: (context) => const ActivitySettingsPage(),
      ),
  ];
}
