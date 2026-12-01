# Local Matrix packages for the iOS NSE development candidate

This record covers the unpublished `0.8.3+1010` development candidate only. Its
root dependency graph selects the two local packages on every platform,
including builds with the iOS NSE repair opt-in disabled. The signed artifact
measurements below cover development iOS builds only. This record does not
change the source statement for the public `0.8.1+1004` binaries.

| Package | Upstream Git object | Candidate source | AGPL-3.0 licence SHA-256 |
| --- | --- | --- | --- |
| `matrix` 6.1.1 | `58e0bd24c6a2d74d727dc92a24dc076144fae43b` | `intergalactic/packages/sdk/` | `499b339f40cfa26e7bb430bab2674c596422bbbef211a9c455fefaa130dcfdc5` |
| `matrix_dart_sdk_drift_db` 0.0.1 | `bb1abba161bd0e7438aa50e4ba8fb46408b69e67` | `intergalactic/packages/adapter/` | `7f8f48e4266aa8fd3033dfaa4bb7f6e83a60c6e099f82d4959b81de90e67cd8f` |

The tracked package directories contain the complete candidate source and
their original, byte-preserved `LICENSE` files. Their upstream repositories are
`https://github.com/commetchat/matrix-dart-sdk.git` and
`https://github.com/commetchat/matrix-dart-sdk-drift-db.git`. The exact combined
modification is [product.patch](product.patch), SHA-256
`f354fe006653d640b5fc55274425c4af218d2262b089d4eda74fbb0b05452fb1`.
[product-manifest.json](product-manifest.json), SHA-256
`c17f9e1496acb33947a22ca1b63bc27acbb3d2ef2112f11f037c37cea4298a55`,
pins the ten changed files and both base Git objects. The app's `pubspec.yaml`
and root `pubspec.lock` select the local paths; the adapter selects `../sdk`.
The app repository contains the Dart source and application build definitions.
Each package also carries a `MODIFICATIONS.md` development notice dated
2026-11-25; these two notice files are additional to the ten-file code patch.
The original upstream generated parts are also tracked byte for byte:
`sdk/lib/matrix_api_lite/generated/model.g.dart` SHA-256
`16790c7c0a8a2e33fb113b3e487f41d9fe4cde9c84e5b702e21a155aa4c1adb6`
and `adapter/lib/database.g.dart` SHA-256
`189cbcc76dc8a7687e1b6f41b34a6dc3e56b77b942181314aafd7fa173f2e932`.

The candidate's exact source is the private Forgejo development pre-release
[`ios-nse-source-73572530`](https://git.ourgalaxy.space/Inter-Galactic-App/Inter-Galactic/releases/tag/ios-nse-source-73572530),
tagged at app commit `73572530432703984165c217a3853a6e85d35cbb`.
Its [source ZIP](https://git.ourgalaxy.space/Inter-Galactic-App/Inter-Galactic/releases/download/ios-nse-source-73572530/inter-galactic-0.8.3+1010-source-73572530.zip)
is 213,216,149 bytes, SHA-256
`60524fdf00045822873bc91fb6583512760ee661ecbfcebfd8a0c4b94c0b4010`.
Nick, the identified recipient, downloaded it while signed in. The received
file's macOS origin metadata matched that exact asset URL; its size, digest and
bytes matched the upload source, and clean extraction produced all 3,921 paths
in the pinned Git tree. Both package `LICENSE` and `MODIFICATIONS.md` files,
the patch and manifest above, tracked root lock and iOS build script and
instructions matched the pinned Git commit. The local source ZIP is not the
sole delivery evidence.

A signed development `Runner.app` was built from that commit with the NSE key
repair explicitly enabled. The four signed bundles, local package resolution,
packaged Flutter licence headings and exact notices were measured in
`Matrix_Dev/docs/agent-control/ios/evidence/nse-key-availability-app-wiring-2026-11-25/u6/SIGNED_REPAIR_ON_DEVELOPMENT_BUILD.md`.
The bundle manifest SHA-256 is
`7f6614a6cc91b03c9b51b573202ab5332ed251f5c093e38365c9723f4fa9de3e`;
the packaged `NOTICES.Z` SHA-256 is
`ef42797282d25a238ce4977fdbc0530e574d623179291412763184d1fa520e2a`.
That earlier signed app was subsequently installed on Nick's development
iPhone under a separate one-device gate. No IPA was exported or public release
made.

The successor development candidate is app commit
`de8452a704cc466221cc53033dce1a9b653cebb2`. Its private Forgejo
pre-release is [`ios-nse-source-de8452a7`](https://git.ourgalaxy.space/Inter-Galactic-App/Inter-Galactic/releases/tag/ios-nse-source-de8452a7),
with [source ZIP](https://git.ourgalaxy.space/Inter-Galactic-App/Inter-Galactic/releases/download/ios-nse-source-de8452a7/inter-galactic-de8452a7-source.zip)
of 213,222,612 bytes, SHA-256
`671fc550ef39407419b37e2390d99e444c2e917d1c4e9562b535e2342f5db8e8`.
Nick's signed-in recipient download matched the upload bytes and digest. It
extracted cleanly to all 3,921 tracked paths. Both package licences and
modification notices, the patch and manifest, tracked lock, and iOS build
instructions were checked in the received tree. A separate `git archive`
reproduction from the pinned commit matched the recipient ZIP byte for byte,
including its 213,222,612-byte size and SHA-256 above.

The successor signed development `Runner.app` was built with the repair opt-in
explicitly enabled. Its build receipt SHA-256 is
`bab553b83fcd79837b0d43c245ef14704cbb8d47a13633ad5121c0c87f2101ed`,
and its whole-bundle manifest SHA-256 is
`9c736b78a4c074b83fea973bd8c5103ca3894bd01fb2a90ae89a5ea52723b65b`.
Runner and NSE CDHashes are `dcd308db9a8a253a5249c3647355d569257ff53e`
and `5e06633ba8b01ec06e0ef9efaf40a28fdd7d0fab`. The packaged
`NOTICES.Z` SHA-256 remains
`ef42797282d25a238ce4977fdbc0530e574d623179291412763184d1fa520e2a`.
The source ZIP and signed bundle remain pinned to the earlier exact commit;
this is a later documentation amendment. That successor was subsequently
installed on Nick's development iPhone under a separate device gate. No IPA
export or production activation occurred. The private recipient route is not a
public release source offer.

The next signed development build uses exact app merge commit
`186b2d38e07fb2f8c90fd718c395909a18edfc79`, whose parents are the
REVIEW-passed NSE burst source `7928dccda1cc938743c96943796d9ad29fe0c9ae`
and Forgejo `main` `2940f6c26ab3bca3024b0093b74741a4a670d551`
with the timeline link-preview stability changes. Its private development
pre-release is
[`ios-nse-source-186b2d38`](https://git.ourgalaxy.space/Inter-Galactic-App/Inter-Galactic/releases/tag/ios-nse-source-186b2d38),
with the [exact source ZIP](https://git.ourgalaxy.space/Inter-Galactic-App/Inter-Galactic/releases/download/ios-nse-source-186b2d38/u6-burst-main-source-186b2d38.zip)
of 213,228,399 bytes, SHA-256
`05dbd02680e6c12786065655e669b630d510b10813ef504a0234a353921b13cf`.
Nick's signed-in recipient download matched the local archive byte for byte;
ZIP integrity and a clean extraction matched all 3,921 tracked Git paths.
Both package licences and modification notices, the product patch and
manifest, root lock and iOS build script matched the tagged Git tree. The
tracked lock is SHA-256
`fb0a6f05aff70de2439e90afa08636bced591ebb51d88c2ab46aa7b4843e8b87`.
The signed repair-on development Runner.app remains local, with build receipt
SHA-256 `98ae4a6e1525fe9e3de2dcc2882ea412303b30f63092ca21d91927001258d8f9`,
whole-bundle manifest SHA-256
`08de67000790e62beef67a6f95a8366a6f42093ce9302f86acfdbfcca2c76d70`,
Runner CDHash `f7355e921bf2d9969943bd6af6308a88058ca807`, NSE CDHash
`24e724836d7fabcd11243b6d315e228582675c9e`, and packaged `NOTICES.Z`
SHA-256 `ef42797282d25a238ce4977fdbc0530e574d623179291412763184d1fa520e2a`.
The ZIP and signed bundle remain pinned to the pre-amendment merge commit.
REVIEW and a separate phone install remain open. No IPA export or public
release occurred.

The later development iPhone candidate is the signed repair-on `Runner.app`
built from exact app source commit
`9af9e2b82409ce2fa1aa85fcc24dc0f86803af50`. Its private pre-release is
[`ios-nse-source-9af9e2b8`](https://git.ourgalaxy.space/Inter-Galactic-App/Inter-Galactic/releases/tag/ios-nse-source-9af9e2b8),
with the [exact source ZIP](https://git.ourgalaxy.space/Inter-Galactic-App/Inter-Galactic/releases/download/ios-nse-source-9af9e2b8/u6-timeline-qa-source-9af9e2b8.zip)
of 213,232,695 bytes, SHA-256
`94c803458378410816d3d7d3654b8be9227cdc54c50dd24a33ce4f0e4fc9903e`.
Nick's signed-in download matched its uploaded bytes and digest; clean
extraction matched all 3,921 tracked Git paths and the two local package
licences, modification notices, patch, manifest, lock and build material.
The [signed-build receipt](https://git.ourgalaxy.space/Inter-Galactic-App/Matrix_Dev/src/commit/f0d939d415283fdbdefd5b41d92ee1876d1053b9/docs/agent-control/ios/evidence/nse-key-availability-app-wiring-2026-11-25/u6/SIGNED_TIMELINE_QA_BUILD_9AF9E2B8.md)
records `build-receipt.json` SHA-256
`57efc3d7fb55967744b597db32b1906e32c71ef4fa0121f830ee5e5df51daf13`,
the 516-entry whole-bundle manifest SHA-256
`6186b52e0d2f73cb7588b2641d7400f26e59682a1616d5279b49fc2ff2b2e4bf`,
and Runner/NSE CDHashes `6984bacea7d80d98d1ae09c01f905edccdcab6b3` /
`6b7f15fd2e43f7125a65146128ac28bab68b1d67`. The packaged `NOTICES.Z`
SHA-256 is `ef42797282d25a238ce4977fdbc0530e574d623179291412763184d1fa520e2a`;
the signed-build record verified the `matrix` and `matrix_dart_sdk_drift_db`
licence headings. After a separate four-profile eligibility gate and published
recovery checkpoint, the [unchanged-bundle install receipt](https://git.ourgalaxy.space/Inter-Galactic-App/Matrix_Dev/src/commit/f0d939d415283fdbdefd5b41d92ee1876d1053b9/docs/agent-control/ios/evidence/nse-key-availability-app-wiring-2026-11-25/u6/TIMELINE_QA_9AF9E2B8_DEVICE_INSTALL.md)
records one successful development iPhone install. The same version on the
prior app prevents a phone-side binary hash claim; the successful installer
invocation is bound to the checked input bundle manifest and CDHashes. This
paragraph is a later documentation amendment: the private source ZIP and
signed bundle retain their original `9af9e2b8` identity. No IPA export,
production activation or public release is claimed. R9–R11 remain open.

A later CI formatting correction changes source bytes on the task branch but
does not rebuild that installed product or replace the recipient ZIP. The
`9af9e2b8` source ZIP contains the earlier `product.patch` SHA-256
`01370c5fcb03b523b3b80ca5c20547ae84bece7ec4f3898d42e89bfd6331bf40`
and `product-manifest.json` SHA-256
`5ed3a222ee1777a21f2b21140b668035130f7deb42c8dfdb8296ab63518db5ab`.
The current patch and manifest hashes at the top of this record identify the
formatted branch source. They do not describe the installed signed bundle or
its earlier source ZIP. Exact-head Forgejo Dart and Repo checks remain open.

| Surface | State | Next evidence / owner |
| --- | --- | --- |
| Structured inventory | required | Candidate fields in both existing Dart rows; IOS and REVIEW verify against resolved lock. |
| Licence and modification capture | required | Tracked package `LICENSE` files, bases, patch and manifest above; IOS verifies hashes. |
| Shipped artifact enumeration | required / development build measured | Signed direct-install Runner/NSE plus Broadcast/Share and bundle manifest at each exact commit; `73572530`, `de8452a7`, `186b2d38` and `9af9e2b8` were installed for development tests. No non-iOS build is established by these measurements. |
| User-visible notice | required / packaged route measured | Built `NOTICES.Z` contains one heading each for `matrix` and `matrix_dart_sdk_drift_db` with AGPL text; device UI access is not claimed. |
| Package inclusion | required / development build measured | Prepared build resolves both local package roots once, with generated Vodozemac-only lock overrides; signed bundle measured. |
| Release and policy notice | required / candidate-only | This record and the candidate paragraph in `docs/policies/SOURCE_OFFER.md`; no public release offer changed. |
| Corresponding source and public offer | required / private recipient route verified | Exact tagged source ZIP, recipient-origin check, digest and clean extraction passed for Nick; public offer remains unchanged. |
| Platform acknowledgement | not applicable | These are Dart packages; native payloads have separate records. |
| Tests and negative controls | required | Isolated source controls, signed build, recipient source-route and development-phone checks retained by IOS; the later installed `9af9e2b8` has a passing reaction-scroll observation and a failing TikTok image observation. NSE R9–R11 remain open. |
| Handoff and release record | required | Consolidated IOS return and separate phone/release gates; IOS/REVIEW. |
