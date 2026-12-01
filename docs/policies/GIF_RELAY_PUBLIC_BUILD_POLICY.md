# GIF Provider Privacy And Build Policy

This policy describes the current source implementation, not the contents or
behavior of every previously distributed binary. The filename is retained for
existing links. Candidate package evidence and published privacy disclosures must
be checked against the actual build before enabling or distributing this feature.

## Current Source Defaults

Public GIF search is unavailable by default. The source does not provision an
approved public direct client and does not resolve a GIF relay. Previously saved
keys and relay settings may remain stored, but are inactive and are not reused
to activate direct requests. A saved setting or old build default is not consent
to switch from relay traffic to direct provider traffic.

A separate private Windows QA capability requires an explicit nonsecret build
flag, a designated process-runtime key and fresh direct-search consent. The flag
defaults off; unsupported targets and missing or invalid runtime input remain
unavailable. Saving consent alone does not create a client or make a request.
This capability is not approval to activate public, mobile or web search.

Normal-client provisioning now has a default-off source framework using a
key-free policy and an ignored generated asset. The checked-in policy permits
classified Windows Debug client input only; disabled builds still do not read
that input, and other channels/platforms refuse enabled provisioning attempts.
Literal legacy key flags refuse; no credential-valued defines are used.
The immutable runtime capability is shared by availability and the factory and
does not make a startup provider request. A product-mode failure does not use
private-QA runtime input, saved keys or a relay.

An eventually approved embedded client key is recoverable from an artifact and
may remain in generated assets/compiler caches. Cleanup of the owned source
payload does not erase those outputs. Provisioned Windows outputs require an
exact asset match, a distinct owned staging location and nonsecret provisioning
metadata; later ordinary builds refuse retained provisioned bundle/metadata.
Separate compiler/cross-build qualification remains required; synthetic helper
tests are not that evidence. Real-key classification, platform/
channel/custody/restrictions/rotation records and authorized packaging remain
required. Normal builds remain unavailable; this framework activates no service.

These source defaults do not establish that historical clients stopped using a
relay, that deployed relay endpoints have been retired, or that an installed
artifact has the same configuration.

## Direct Requests And Consent

When explicitly enabled for an approved client, searches and Featured requests go
directly to KLIPY. The provider receives the API credential and search text or
pagination context where applicable, together with network-visible connection
information. Opening the picker can request Featured results and automatically
load visible previews; it is not a metadata-only action.

Sender consent explains direct searches, previews and share reports. The current
share report follows a successful Matrix send and includes the originating
selection ID and original search text when present. Room encryption does not hide
these provider requests. Disabling search or closing a view does not retract
already transmitted data or guarantee immediate cancellation of in-flight work.
Before starting a share report after a successful Matrix send, GIF search and
direct-search consent must both still be enabled. Revoking either while the
send is pending suppresses the later report without undoing the Matrix send.
This admission check does not retract or cancel an already-started report.

General > Media exposes separate GIF search and Enable GIF playback choices,
with distinct confirmations. Timeline playback requires fresh default-off
`gifPlaybackEnabled` device consent; old search and animation preferences do not
grant it. Revoking either choice does not change the other. The search OFF-to-ON
popup is retained, and FAQ: Privacy opens the existing Help FAQ route with the
two-consent/direct-contact explanation instead of a separate informational dialog.

With playback off, recognized KLIPY timeline messages are plain provider links:
no manual-load card, image, automatic unfurl or provider fetch. On supported
targets, explicit playback consent allows automatic direct media loading, which
can reveal network address and viewing time outside room E2EE. Context/store
changes, revocation and disposal fence stale playback. Reduced motion and pause
retain the first decoded frame. Unsupported/web playback stays a non-fetching
plain-link fallback; deliberate browser link opening is a separate contact.
Picker previews remain governed by search consent. Other Matrix clients may
handle the same links differently. Saving either preference is not activation.

## Messages, Storage And Playback

Sharing sends a provider link and a finite validated metadata envelope as a Matrix
text event; this path does not upload GIF bytes to a homeserver. The selected URL
and allowed metadata remain message data subject to ordinary Matrix history,
device-database and recipient retention. They are not ephemeral playback buffers.
The event has no explicit search-query field, but provider-supplied text may
naturally contain the same words as a search.

The scoped native loader uses immediate caller-owned bytes, frames and codecs,
without an app-managed GIF disk cache or global image cache. Actual byte,
destination, redirect, type and decode-admission bounds remain enforced. Native
media requests specify no-store; that is not a provider/CDN retention promise or
proof that operating-system swap, crash dumps or other clients retain nothing.
Disposal prevents stale frame publication and releases owned resources; transport
deadlines, not an immediate caller cancellation guarantee, bound pending fetches.

Other Matrix clients and external browsers may handle shared links differently,
including link previews or automatic fetching. This app cannot promise control
over those clients. Web inline playback is unavailable in the current loader.

## Credential And Disclosure Requirements

### Controlled Windows Debug Input

The source supports an explicitly opted-in Windows Debug client credential
input under `ig.klipy.windows-client.v1`; no credential is supplied by this
repository or enabled in a default build. A maintainer who supplies a key owns
its provider authorization, scope, attribution, request monitoring and
rotation/revocation. This build input is not a claim that Release, mobile, web
or public distribution is authorized for any particular maintainer's key.

Use a separately protected local input, never a literal key argument/define or
an implicit legacy environment fallback. The key is recoverable from a resulting
package; private staging is not a claim of binary secrecy. Keep such artifacts
out of ordinary release/upload selection. After a provisioned build, the
maintained guard refuses credential-bearing raw output or generated cache
residue, including `build/flutter_assets/assets/config/klipy_client.build.json`.
Only after the owning build has settled may a verified owned output/cache be
isolated into private retention. Never bypass the guard with direct Flutter,
adopt unknown residue, or purge shared caches. Input/policy changes do not
reconfigure an already-running build service; no global service activation
is implied. Runtime search and playback still require their separate consent.

### Authenticated Homeserver Public Client (Source Contract)

The reviewed `ig.gif.direct.openid.v1` design is a distinct, default-off source path. It may return a copyable public client key only to a Matrix OpenID-verified account on the configured canonical homeserver after that account opts in to direct GIF search. Its POST must never use a bundled key, an anonymous configuration fallback, a Matrix access/refresh token or browser cookies. Web transport must set credentials mode `omit` and send no `Cookie` header, even for same-origin requests. Search, media and share reporting remain direct from the end-user client; Services does not relay or cache them.

The app supplies a client and protocol support, not a provider key, GIF relay or provider-compliance guarantee. Each maintainer who configures a public client key or relay is responsible for its provider permission and terms, attribution, reporting, and any actual account-specific restrictions. Declared platforms/channels are implementation and rollout controls; this source does not assert a separate provider grant per operating system or build channel. The Windows Debug build input and authenticated homeserver route are separate configurations. Missing route security or client qualification keeps the authenticated capability unavailable. A delivered public key can be copied; the maintainer must arrange provider rotation or revocation when needed.

An operator enabling this route must verify public GET isolation, trusted proxy peer/header handling, and Synapse access/error-log redaction of the OpenID `access_token` query value. The route is default off. Source support is not a deployed service, a supplied key, provider approval or an operator's activation decision.

### Native Playback Requests

Native playback requests identity content encoding and suppresses the SDK's
default User-Agent. Automatic decompression is disabled; an encoded response
still refuses. Synthetic loopback and mock checks qualify this source contract,
not provider-wire observations or a new native/device acceptance result.

### Retained Build Outputs

On non-Windows hosts, cancellation signals the direct SDK process without an
extra shell. Root-process exit alone does not prove descendant settlement;
unconfirmed cleanup still fails closed with exit 75. That outcome does not
assert a credential file exists: enabled provisioning remains Windows-only.
Do not reinterpret a root-exit acknowledgement as whole-tree release.

The guard can isolate an owned prior product into private
`build/klipy-prior` retention. It does not automatically prune that directory.
Before manual cleanup, establish that the originating build and its child
processes have settled, identify each retained product and any active claim,
and preserve the replacement artifact and evidence needed for recovery.
Unknown ownership, unresolved cleanup or a still-needed rollback is a stop
condition. Credential-bearing products must stay in protected private storage;
neither age nor a successful later build makes them safe to publish.

### General Requirements

- Do not embed a provider administrative credential or an unapproved key in public
  builds. Public client-key classification, distribution, restrictions and
  revocation remain a separate prerequisite; a hidden dashboard value or
  obfuscated binary is not secret protection.
- Private QA runtime input must not enter source, command arguments, build defines,
  packages, shared preferences, screenshots or exported logs. Existing inactive
  saved keys are not automatically erased by this policy.
- Keep raw credentials, request URLs, queries and unreviewed payloads out of
  diagnostics. Fixed typed diagnostic summaries do not prove that every operating
  system, provider, network tool or unrelated log sink is free of sensitive data.
- Keep provider attribution and supplied source details accurate. The picker uses
  Search KLIPY; shared cards identify KLIPY. Do not infer provider endorsement or
  silently omit unsupported required attribution or delivery semantics.
- Do not proxy, mirror or create a partner media cache without the required
  permission. Ads disabled does not mean the provider collects no data.

Read the [KLIPY API terms](https://klipy.com/support/api-terms),
[privacy policy](https://klipy.com/support/privacy-policy) and
[integration and attribution guidance](https://docs.klipy.com/).
Public notice links, privacy wording and platform declarations must match the
enabled artifact. This policy is not general provider redistribution clearance,
native/device privacy proof or authorization to publish a build.
