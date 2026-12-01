import 'package:intl/intl.dart';

abstract final class OptionalServicesStrings {
  static String get optionalServicesTitle =>
      Intl.message('Optional Services', name: 'optionalServicesTitle');
  static String get optionalServicesGif =>
      Intl.message('GIF search', name: 'optionalServicesGif');
  static String get optionalServicesPreview => Intl.message(
    'Optional link-preview service',
    name: 'optionalServicesPreview',
  );
  static String get optionalServicesHomeserver =>
      Intl.message('Use homeserver', name: 'optionalServicesHomeserver');
  static String get optionalServicesCustom =>
      Intl.message('Custom', name: 'optionalServicesCustom');
  static String get optionalServicesOff =>
      Intl.message('Off', name: 'optionalServicesOff');
  static String get optionalServicesScope => Intl.message(
    'Saved for this account on this device. Not synced.',
    name: 'optionalServicesScope',
  );
  static String get optionalServicesNotActive => Intl.message(
    'How these choices are used',
    name: 'optionalServicesNotActive',
  );
  static String get optionalServicesNotActiveDetail => Intl.message(
    'Link previews use the selected service where this device supports it. Standard Matrix previews and privacy choices still apply. GIF search keeps its separate setup in General > Media.',
    name: 'optionalServicesNotActiveDetail',
  );
  static String get optionalServicesGifDetail => Intl.message(
    'These GIF choices are saved for this account. GIF search currently uses the separate setup in General > Media.',
    name: 'optionalServicesGifDetail',
  );
  static String get optionalServicesPreviewDetail => Intl.message(
    'An optional service in addition to standard Matrix link previews.',
    name: 'optionalServicesPreviewDetail',
  );
  static String get optionalServicesPrivacyDetail => Intl.message(
    'Applies to all accounts on this device when the homeserver or selected preview service returns an incomplete preview.',
    name: 'optionalServicesPrivacyDetail',
  );
  static String get optionalServicesPrivacy =>
      Intl.message('Direct preview fallback', name: 'optionalServicesPrivacy');
  static String get optionalServicesPrivacyOff =>
      Intl.message('Off', name: 'optionalServicesPrivacyOff');
  static String get optionalServicesPrivacyUnencryptedOnly => Intl.message(
    'In unencrypted chats only',
    name: 'optionalServicesPrivacyUnencryptedOnly',
  );
  static String get optionalServicesPrivacyAllChats =>
      Intl.message('All chats', name: 'optionalServicesPrivacyAllChats');
  static String get optionalServicesPrivacyMoreInfo => Intl.message(
    'About direct preview fallback',
    name: 'optionalServicesPrivacyMoreInfo',
  );
  static String get optionalServicesPrivacyMoreInfoDetail => Intl.message(
    'The app first uses your homeserver or selected preview service. If that preview is incomplete, direct fallback may fetch supported TikTok, Instagram, or Reddit metadata, thumbnails, or site icons. The provider or image host may receive your IP address; the homeserver, service, and linked site may receive the URL.',
    name: 'optionalServicesPrivacyMoreInfoDetail',
  );
  static String get optionalServicesNoAccount =>
      Intl.message('No account selected', name: 'optionalServicesNoAccount');
  static String get optionalServicesNoAccountDetail => Intl.message(
    'Sign in with a Matrix account to save optional service choices.',
    name: 'optionalServicesNoAccountDetail',
  );
  static String get optionalServicesAccountUnavailable => Intl.message(
    'Account settings unavailable',
    name: 'optionalServicesAccountUnavailable',
  );
  static String get optionalServicesAccountUnavailableDetail => Intl.message(
    'The Matrix account or local settings are not ready. Your saved choices have not changed.',
    name: 'optionalServicesAccountUnavailableDetail',
  );
  static String get optionalServicesRetry =>
      Intl.message('Retry', name: 'optionalServicesRetry');
  static String get optionalServicesDestination =>
      Intl.message('Saved destination', name: 'optionalServicesDestination');
  static String get optionalServicesSource =>
      Intl.message('Source', name: 'optionalServicesSource');
  static String get optionalServicesNone =>
      Intl.message('None', name: 'optionalServicesNone');
  static String get optionalServicesUserChoice =>
      Intl.message('Your choice', name: 'optionalServicesUserChoice');
  static String get optionalServicesCustomSource => Intl.message(
    'Custom URL; availability not checked',
    name: 'optionalServicesCustomSource',
  );
  static String get optionalServicesAdvertised => Intl.message(
    'Advertised by your homeserver',
    name: 'optionalServicesAdvertised',
  );
  static String get optionalServicesSaved =>
      Intl.message('Saved', name: 'optionalServicesSaved');
  static String get optionalServicesDraft =>
      Intl.message('Not saved', name: 'optionalServicesDraft');
  static String get optionalServicesSaving =>
      Intl.message('Saving', name: 'optionalServicesSaving');
  static String get optionalServicesChecking =>
      Intl.message('Checking', name: 'optionalServicesChecking');
  static String get optionalServicesAvailable =>
      Intl.message('Advertised', name: 'optionalServicesAvailable');
  static String get optionalServicesRevalidated => Intl.message(
    'Advertised; checked before use',
    name: 'optionalServicesRevalidated',
    desc: 'Observed capability without a reusable endpoint; not activation',
  );
  static String get optionalServicesRevalidatedDetail => Intl.message(
    'Your homeserver advertised this service. Its address is not cached; discovery is checked again before use. Existing privacy choices still apply.',
    name: 'optionalServicesRevalidatedDetail',
    desc:
        'No-cache discovery status is presentation only and does not grant consent',
  );
  static String get optionalServicesNotOffered =>
      Intl.message('Not offered', name: 'optionalServicesNotOffered');
  static String get optionalServicesUnavailable =>
      Intl.message('Unavailable', name: 'optionalServicesUnavailable');
  static String get optionalServicesInactive =>
      Intl.message('Not active', name: 'optionalServicesInactive');
  static String get optionalServicesLoadingTitle => Intl.message(
    'Checking your homeserver',
    name: 'optionalServicesLoadingTitle',
  );
  static String get optionalServicesLoadingDetail => Intl.message(
    'You can still save Custom or Off. A later refresh will not replace your choice.',
    name: 'optionalServicesLoadingDetail',
  );
  static String get optionalServicesMissingTitle => Intl.message(
    'Your homeserver does not offer this service',
    name: 'optionalServicesMissingTitle',
  );
  static String get optionalServicesMissingDetail => Intl.message(
    'You can save a custom HTTPS service or choose Off. No other optional provider is selected automatically.',
    name: 'optionalServicesMissingDetail',
  );
  static String get optionalServicesInactiveDetail => Intl.message(
    'Homeserver discovery is unavailable for this account on this device. Saved choices are kept.',
    name: 'optionalServicesInactiveDetail',
  );
  static String get optionalServicesFailureTitle => Intl.message(
    'Could not check your homeserver',
    name: 'optionalServicesFailureTitle',
  );
  static String get optionalServicesFailureDetail => Intl.message(
    'No new service was selected. Your saved choices are kept; you can retry or choose Custom or Off.',
    name: 'optionalServicesFailureDetail',
  );
  static String get optionalServicesCustomGifUrl =>
      Intl.message('GIF relay HTTPS URL', name: 'optionalServicesCustomGifUrl');
  static String get optionalServicesCustomPreviewUrl => Intl.message(
    'Preview service HTTPS URL',
    name: 'optionalServicesCustomPreviewUrl',
  );
  static String get optionalServicesSaveUrl =>
      Intl.message('Save URL', name: 'optionalServicesSaveUrl');
  static String get optionalServicesValidationHelp => Intl.message(
    'Checks address format only. No search, preview request or availability check is sent.',
    name: 'optionalServicesValidationHelp',
  );
  static String get optionalServicesInvalidUrl => Intl.message(
    'Use an HTTPS URL with a public DNS hostname, a plain path, and no credentials, query or fragment.',
    name: 'optionalServicesInvalidUrl',
  );
  static String get optionalServicesSaveFailed => Intl.message(
    'Could not save this choice. Your previously saved choice is kept. Please try again.',
    name: 'optionalServicesSaveFailed',
  );
  static String get optionalServicesSetUp =>
      Intl.message('Set up custom service', name: 'optionalServicesSetUp');
  static String get optionalServicesLegacyTitle => Intl.message(
    'Older setup needs your choice',
    name: 'optionalServicesLegacyTitle',
  );
  static String get optionalServicesLegacyDetail => Intl.message(
    'Older explicit setup is retained. Review it to choose whether to use a saved relay for this account.',
    name: 'optionalServicesLegacyDetail',
  );
  static String get optionalServicesLegacyReview =>
      Intl.message('Review older setup', name: 'optionalServicesLegacyReview');
  static String get optionalServicesLegacyAccount => Intl.message(
    'Assign only to this account:',
    name: 'optionalServicesLegacyAccount',
  );
  static String get optionalServicesAssignRelay => Intl.message(
    'Use relay for this account',
    name: 'optionalServicesAssignRelay',
  );
  static String get optionalServicesLegacyKey => Intl.message(
    'A saved provider key remains unassigned. It will not be copied or sent to a relay. Account-specific provider-key setup is not available here yet.',
    name: 'optionalServicesLegacyKey',
  );
  static String get optionalServicesKeySetup => Intl.message(
    'Personal provider-key setup',
    name: 'optionalServicesKeySetup',
  );
  static String get optionalServicesKeySetupDetail => Intl.message(
    'Account-specific provider-key entry is not available here yet. Existing device-wide GIF setup remains in General > Media.',
    name: 'optionalServicesKeySetupDetail',
  );
  static String get optionalServicesClose =>
      Intl.message('Close', name: 'optionalServicesClose');
  static String get optionalServicesRetainedKeyDetail => Intl.message(
    'Previous GIF key is retained but inactive. Assigning it does not enable search or send it to a provider.',
    name: 'optionalServicesRetainedKeyDetail',
    desc: 'Inactive retained GIF key account association',
  );
  static String get optionalServicesAssignKey => Intl.message(
    'Assign retained key to this account',
    name: 'optionalServicesAssignKey',
    desc: 'Inactive retained GIF key account association',
  );
  static String get optionalServicesClearKey => Intl.message(
    'Remove key association; keep original',
    name: 'optionalServicesClearKey',
    desc: 'Inactive retained GIF key account association',
  );
  static String get optionalServicesKeyOtherAccount => Intl.message(
    'The retained key is associated with another Matrix account.',
    name: 'optionalServicesKeyOtherAccount',
    desc: 'Inactive retained GIF key account association',
  );
}
