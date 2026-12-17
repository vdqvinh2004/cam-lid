# ADR 0004: Distribution through GitHub releases, ad-hoc signed, no notarization, no in-app updater

- **Status:** Accepted (owner decision, 2026-11-03); decision 4 amended 2026-11-09 (see Amendment)
- **Affects:** README, `scripts/release.sh`, the Updates window; supersedes the signed-beta plan (spec 006, M5–M7)
- **Builds on:** [ADR 0001](0001-persistent-helper-and-strict-experimental-mode.md) (no Apple-side registration)

## Context
CamLid is open source (MIT). The owner will not publish through the App Store and has no Apple Developer account, so
there is no Developer ID certificate and no notarization. Users download a release from GitHub. Three facts shape the
release:

1. A downloaded, ad-hoc signed app is quarantined and Gatekeeper rejects it until the user approves it (*Open Anyway*
   or `xattr -dr com.apple.quarantine`). That friction cannot be removed without Apple's certificate.
2. The root helper pins the code hash (CDHash) of the exact app and helper it was installed with. A released zip is
   therefore self-consistent: the pin is made on the user's Mac at install time. It also means every update needs the
   helper reinstalled (one administrator prompt), which the app already offers.
3. The previous updater could not be used: it needs a Developer ID to be eligible, its framework failed a
   deep signature check inside an ad-hoc bundle (`codesign --verify --deep --strict`), which would make a downloaded
   copy read as "damaged" (not bypassable) instead of "unidentified developer" (bypassable), and it forced a
   library-validation exception on the app.

## Decision
1. **Releases are zips on GitHub Releases**, built on the owner's Mac by `scripts/release.sh` (the project needs
   Xcode 27) and uploaded deliberately. Early versions are marked pre-release. Apple silicon, macOS 14 or later.
2. **Ad-hoc signed, hardened runtime, no entitlements, no nested code.** The script fails the build unless
   `codesign --verify --deep --strict` passes before and after the zip, the app is arm64 only, carries no entitlements
   or frameworks, and its version matches. A Debug build keeps the library-validation exception for Xcode's debug dylib.
3. **Trust comes from verification, not from a vendor:** each release note lists the zip's SHA-256 and the CDHash of the
   app and of the helper, the source is public, and anyone can build the same thing.
4. **The previous updater is removed.** *Check for Updates…* asks GitHub's public releases API (pre-releases included) only when
   clicked, compares versions, and offers to open the Releases page. The app never downloads or installs an update.
5. **Open source hygiene:** SECURITY.md (a root helper deserves a reporting path), CONTRIBUTING.md (including how to
   qualify another Mac), the MIT licence, and a note that bundled agent marks stay with their owners.

## Consequences
- Users see a one-time Gatekeeper prompt and update by hand. The README and every release note say so up front.
- No Apple dependency, no certificate to guard, no appcast, no update signing key.
- Smaller app (the 19 MB updater framework is gone) and less code running as the user.
- There is no notarization scan: the SHA-256 and CDHash checks, and the public source, are the only assurance. A build
  from a modified source has a different CDHash and is not accepted by a helper installed from another build.
- If the owner later obtains a Developer ID, notarization and an in-app updater can be added without changing the helper
  pinning model.

## Not decided here
Intel Macs (the support rows are Apple silicon), a Homebrew cask, and CI builds (a GitHub runner with Xcode 27 is
needed first). The `camlid` command-line tool ships inside the app bundle (Contents/Helpers/camlid), sealed by the
app's signature.

## Amendment (2026-11-09): opt-in daily check

Decision 4 is amended for the release after 0.1.0 ([spec 021](../../specs/021-automatic-updates/spec.md)). *Check for
Updates…* stays the manual check. A new setting, Check, is off by default (on by default from 1.1.2, CamKit 0.8.0: Cam Group rule of 2026-12-17). When the owner turns it on, CamLid asks
GitHub's public releases API at most once a day while it runs, and shows "Update available" with a link to the Releases
page. The request is the same as the manual one: no account, no cookies, and no system profile.

Install is still excluded. The app never downloads or installs an update, and no in-app updater is added until the owner
has a Developer ID (see the consequences above and [spec 020](../../specs/020-v1-gates/spec.md), gate G1). Until the
setting ships, decision 4 stands as written.

## Amendment (2026-11-18): in-app install (spec 026)

Decision 4 is amended for v0.3. The owner decided (D1, 2026-11-18) that an install needs no Developer ID. After a click on
*Update to <version>*, CamLid downloads the release from GitHub, checks its SHA-256 against the published checksum, checks
that the unpacked app is signed by the release certificate the running app is signed with, with the same identifier and
the version the release names, replaces the app and starts the new version. Nothing is installed without that click, and an
update never changes the root helper. Notarization stays out of scope, and gate G1 stays open. This amendment leaves
the admin-install gap in SECURITY.md open. Spec 021 named it a precondition of install mode; the owner accepted it for 0.3 on 2026-11-18.
