# Source Offer

This page identifies the corresponding-source routes for distributed material.
It describes source availability and release scope; it is not a statement of
legal sufficiency.

## Current public binaries

The current public Windows and Android release is `0.8.1+1004`. Source for the
application and the components listed below is available from:

- Application source: `https://github.com/Inter-Galactic-App/Inter-Galactic-Chat`
- Corresponding-source index and archives: `https://app.ourgalaxy.space/source/`

Windows and Android were built from different commits for this release, so they
have separate corresponding-source archives. The repository snapshot above is
the Windows source; `SOURCE-CORRESPONDENCE-0.8.1+1004.md` under `/source/`
names each platform's build commit and the archive that matches it.

Earlier releases remain covered by the source route associated with the
material they conveyed. A later build is a candidate until it is distributed;
do not use a candidate hash or component record to describe an earlier public
binary.

## Component routes

| Component family | Delivered scope | Source route |
| --- | --- | --- |
| Inter Galactic modified Commet fork | Distributed app packages | Application source repository and fork notices. |
| FFmpeg tool binaries | Earlier Windows releases that included them | Versioned FFmpeg source archive and published build definition under `/source/`. |
| `libmpv-2.dll` | Windows releases that include the DLL | libmpv source route and its separate FFmpeg source route under `/source/`. |
| Apple media frameworks | Distributed iOS packages containing the frameworks | Versioned corresponding-source archives and applicable patches under `/source/`. |
| libwebrtc | Distributed packages containing the recorded libwebrtc payload | The pinned source repositories and revisions named in the release source index. |
| ClearURLs rules | Packages containing `clearurls.json` | Pinned ClearURLs source revision and LGPL route. |
| vodozemac Rust crate tree | Supported packages that contain the compiled tree | The application source route and the recorded crate-source evidence. |
| DeepFilterNet libDF Rust crate tree | Windows `df.dll` and Android `libdf.so` in `0.8.1+1004` | No corresponding-source offer is added solely for this tree: the captured 109-package closure and Rust standard library declare permissive-only terms. The retained native-payload receipts identify the historical binary scope; the 109-package in-app notice was registered later and requires verification in a future package before recipient delivery is claimed. |

### Upstream source reference for Android desugaring 2.1.5

The Android core-library desugaring runtime's upstream
[release-preparation source](https://github.com/google/desugar_jdk_libs/tree/73170c345e6a762fc6a1f0301bb15218850023ef)
declares `desugar_jdk_libs` 2.1.5 and configuration dependency 2.1.5.
Its [BUILD target](https://github.com/google/desugar_jdk_libs/blob/73170c345e6a762fc6a1f0301bb15218850023ef/BUILD)
is selected with `bazel build maven_release_jdk11`; this is an inspected
upstream target, not a tested complete build recipe or independently proven
source for the published Maven JAR. The [versioned component record](../release/evidence/license-sources/desugar-jdk/2.1.5/SOURCE.md)
contains the exact licence text, artifact identity and correspondence limits.
This upstream reference does not identify a newly served corresponding-source
archive or assert that historical app-source ZIPs contain this library.
Complete covered-source/build-material delivery and the applicable recipient
source-access route remain separate from this source reference.

### iOS patched-wrapper source identity

The `0.8.3+1010` development dependency graph selects locally modified
`matrix` and `matrix_dart_sdk_drift_db` source trees on every platform,
including builds with the iOS NSE repair opt-in disabled. The signed artifact
evidence below covers development iOS builds only. The
[candidate source record](../release/evidence/license-sources/matrix-nse-local/SOURCE.md)
pins the upstream commits, original AGPL-3.0 licence files, exact patch and
tracked package paths. Its complete source and build material are in an
[access-controlled Forgejo development ZIP](https://git.ourgalaxy.space/Inter-Galactic-App/Inter-Galactic/releases/download/ios-nse-source-73572530/inter-galactic-0.8.3+1010-source-73572530.zip)
for app commit `73572530432703984165c217a3853a6e85d35cbb`, SHA-256
`60524fdf00045822873bc91fb6583512760ee661ecbfcebfd8a0c4b94c0b4010`.
Nick downloaded that exact archive, and IOS verified the received bytes. It is
bound to a locally retained signed development Runner.app and its packaged
notices in the candidate source record. That earlier signed development app
was subsequently installed on Nick's iPhone under a separate device gate.
The successor app at commit `de8452a704cc466221cc53033dce1a9b653cebb2`
has a separate
[access-controlled source ZIP](https://git.ourgalaxy.space/Inter-Galactic-App/Inter-Galactic/releases/download/ios-nse-source-de8452a7/inter-galactic-de8452a7-source.zip),
213,222,612 bytes, SHA-256
`671fc550ef39407419b37e2390d99e444c2e917d1c4e9562b535e2342f5db8e8`.
Nick's signed-in download and clean extraction were verified against this
commit and its locally retained signed Runner.app. That successor was then
installed on his development iPhone under a separate device gate.
The next development candidate merges the NSE burst correction
with Forgejo main and is signed from exact commit
`186b2d38e07fb2f8c90fd718c395909a18edfc79`. Its
[private source ZIP](https://git.ourgalaxy.space/Inter-Galactic-App/Inter-Galactic/releases/download/ios-nse-source-186b2d38/u6-burst-main-source-186b2d38.zip)
is 213,228,399 bytes, SHA-256
`05dbd02680e6c12786065655e669b630d510b10813ef504a0234a353921b13cf`.
Nick's signed-in download matched the local archive byte for byte and cleanly
extracted to the exact tagged Git paths. Its signed repair-on Runner.app is
retained locally and was subsequently installed for development testing.
The later signed and installed development iPhone bundle was built from exact
app commit `9af9e2b82409ce2fa1aa85fcc24dc0f86803af50`. Its
[private source ZIP](https://git.ourgalaxy.space/Inter-Galactic-App/Inter-Galactic/releases/download/ios-nse-source-9af9e2b8/u6-timeline-qa-source-9af9e2b8.zip)
is 213,232,695 bytes, SHA-256
`94c803458378410816d3d7d3654b8be9227cdc54c50dd24a33ce4f0e4fc9903e`.
Nick's signed-in download and clean extraction matched that exact commit. The
[candidate source record](../release/evidence/license-sources/matrix-nse-local/SOURCE.md)
binds the signed-build receipt, whole-bundle manifest, packaged `NOTICES.Z`,
and unchanged-bundle development install to that same source commit. This is a
later documentation amendment; the ZIP and signed bundle remain pinned to
`9af9e2b8`. None of these candidates has an IPA export or public release;
the public `0.8.1+1004` offer above is unchanged.

An iOS-only `flutter_vodozemac`/Dart `vodozemac` 0.5.0 variant uses
upstream Famedly commit `1bdded7dd13d26b3f77c4287c9321f7cf924dec9`
plus the exact modification, manifest and build instructions tracked at
`intergalactic/ios/patches/dart-vodozemac/`. Its source record is
`docs/release/evidence/license-sources/dart-vodozemac-ios-patch/SOURCE.md`.
This is the modified AGPL wrapper, not the unpatched hosted package named by
the committed default lock. The candidate ZIP above contains this patch,
manifest and build material as part of the exact app source; it does not
change the current public release offer.

### Windows and website Android APK 0.8.2+1012 candidate

The Windows installer and Android APK staged for website distribution were
built from the same frozen application source commit,
`92733b49cf164f8c2a8dc3c669a91adcb89c8620`. That commit identifies the binary
build. The recipient source is a sanitized snapshot of a documentation-only
descendant of that commit; the documentation changes do not change the binary
build inputs. The snapshot includes the vendored Matrix SDK and Drift adapter
source trees and their license files. The
[component source record](../release/evidence/license-sources/matrix-nse-local/SOURCE.md)
identifies their upstream revisions and local modifications.

The [HTTPS corresponding-source index](https://app.ourgalaxy.space/source/)
is the recipient route for this release. At publication, the `v0.8.2+1012`
application source tag and the archive listed in that index must expose the
same sanitized recipient source tree, not the unmodified binary build tree.
This section does not claim that the archive, tag, or binaries are live.
iOS is deferred and is not covered by this candidate offer. The existing
`0.8.2+1011` offer and earlier source routes are unchanged.

### Windows 0.8.2+1011 maintenance-release libwebrtc source pins

The public application-source tag `v0.8.2+1011` corresponds to the tested
Windows `0.8.2+1011` maintenance release. It uses WebRTC core
`https://github.com/Inter-Galactic-App/webrtc-core`, branch
`intergalactic/windows-streaming-m137`, commit
`c6bf02fe64a993fa9d34d44957db71615ec98ddd`, and libwebrtc wrapper
`https://github.com/Inter-Galactic-App/libwebrtc`, branch
`intergalactic/windows-hardware-h264`, commit
`cdd3c9a98e93f911a67489ecaa3968b730baf8a4`.
The measured DLL has SHA-256
`ED53C3D4ADA4F442658465F487CCC091A858C0A541812D489CC3839992D0BE42`.
The same native bytes and source pair were published for Windows
`0.8.1+1004` and remain recorded in its release record. The build instructions
are in the WebRTC fork rebuild kit. The application source is also distributed
as `intergalactic-0.8.2+1011-source.zip` from the corresponding-source route
above. Publishing the source tag and archive does not by itself prove binary or
updater activation; the served `latest.json`, installer, checksums, and their
independent readback remain the distribution evidence for that separate gate.

### Historical selected Windows 0.8.2+1008 libwebrtc source pins

The Windows `0.8.2+1008` release used the same WebRTC core commit and libwebrtc
wrapper `c8619a6d98d49939b6affe642a037d9f5a6ed9d5`. Its measured DLL SHA-256 was
`2899E370BC49BA746FB61E3E610CC473B945738EF87C67BBC311552F5810C209`.
The versioned evidence remains at
`../release/evidence/license-sources/libwebrtc-windows/0.8.2+1008.md`.

### Historical Windows 0.8.1+1004 libwebrtc source pins

The Windows `0.8.1+1004` release record uses these source revisions:

- WebRTC core: `https://github.com/Inter-Galactic-App/webrtc-core`, branch
  `intergalactic/windows-streaming-m137`, commit
  `c6bf02fe64a993fa9d34d44957db71615ec98ddd`.
- libwebrtc wrapper: `https://github.com/Inter-Galactic-App/libwebrtc`, branch
  `intergalactic/windows-hardware-h264`, commit
  `cdd3c9a98e93f911a67489ecaa3968b730baf8a4`.

## Package boundaries

- The current Windows package contains `libmpv-2.dll`; it does not contain the
  removed FFmpeg tools.
- Android and Apple payloads must be measured against the final candidate before
  their component hashes or package scope are updated.
- The libDF Rust runtime has its own delivered-payload record and permissive
  source-offer classification. DeepFilterNet3, Hush, and other model artifacts
  remain separate inventory/evidence records; this page does not infer their
  package inclusion from the libDF runtime.
- System libraries supplied by a platform are not application-bundled source
  obligations.

## Notices and attribution

Use the [third-party notice index](THIRD_PARTY_NOTICES.md) for licence-text
access and the [structured inventory](../release/THIRD_PARTY_LICENSES.json)
for component identity, platform scope, and evidence references.

The listed routes must remain available for the releases to which they apply.
