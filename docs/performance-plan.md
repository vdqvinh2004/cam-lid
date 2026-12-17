# CamLid performance plan — v1.1.0 comparison

Scope: non-root, offline work only. Keep macOS 14+, Swift 6, arm64, CamKit 0.7.0, English and Vietnamese, UI semantics, Shortcuts, CLI, and the full provider set. Do not launch the app, CLI or helper, inspect user processes or session files, use privileged services, change permissions or assert power. No release, update, installation or replacement of an installed app.

## 1. Establish controls

- **1a — package inventory.** The SHA-256 sidecar for `dist/CamLid-1.1.0-macos-arm64.zip` passes. ZIP: 5,336,344 bytes; regular files: 8,956,178 bytes, excluding the 15-byte CLI symlink. The executable is 4,835,440 bytes, `Assets.car` 2,493,016, fallback icon 68,439 and power helper 716,256. HEAD `e9d7a76` differs from the tag only in documentation and a manifest comment.
- **1b — paired builds.** Compare with an additional control rebuilt from the tag using the same SDK, arm64 Release flags, offline pinned CamKit revision `263d7b1f765e3176693454f0e2c24fe500dba6ce`, path remapping, ad-hoc hardened signing and `ditto` as the candidate. Separate certificate, toolchain and packaging differences from code effects. Never distribute an ad-hoc rebuild as an update.

## 2. Reduce the package

- **2a — assets.** Test the Xcode Release-only space optimization on the existing icon. Check asset variants, generated fallback, byte delta, Debug settings and project generator consistency. Do not drop appearances, remove UI assets or resize the original artwork.
- **2b — executable.** Verify the existing linker flags and inspect the remaining cost. Do not trade away latency for size without paired evidence. No change to signing, helper, entitlements, deployment target or CLI link.

## 3. Reduce repeated CPU work

- **3a — immutable provider indexes.** Identify repeatedly derived catalog values in detection, settings and the agent display. Reuse only immutable values with stable order; no caching of user selection, availability, localized UI or live readings. Check provider coverage and precedence.
- **3b — agent rows.** Replace per-provider reconstruction of the complete normalized task list with one projection per badge request. Preserve task ordering, hashed IDs, provider attribution, evidence ages, uncertainty, editor counts, activity samples and disabled rows. Compare empty, mixed and large synthetic inputs, including stale evidence.

## 4. Limit temporary memory

- **4a — history.** Combine filters on loaded records without changing retention, timestamps, UUID tie ordering, redaction or disk access. Test each optional filter and combinations; compare the same synthetic records and measure allocations or time separately.
- **4b — retention.** Review any memory trade-offs in new indexes and history sorting. Reject unbounded caches and any change to journal, path validation, rotation or deletion. Report peak footprint only with process-level evidence.

## 5. Reduce idle cost without delaying safety

- **5a — wakeups.** Inspect work on busy and idle refreshes. Preserve one-second active ticks, every-fifth-tick idle refresh, sensor/thermal freshness and all observer, lock and lease deadlines. Target redundant work within a refresh, not fewer safety checks.
- **5b — agent polling.** Check repeated provider-related work at each process scan. Keep same-user boundaries, read consent, failure states and Orca freshness. Never sample real processes, AX, devices or private files for benchmarks.

## 6. Keep interactions responsive

- **6a — dashboard.** Trace the menu, utility state and CLI badge paths. Reuse within a single synchronous call only if no intervening change could make results stale. No cross-refresh cache. Preserve displayed counts, accessibility and sleep-decision inputs.
- **6b — verification.** Use isolated synthetic UI/state tests where safe. Distinguish component latency from actual startup, click-to-display, UI smoothness and device power. No visible UI changes planned.

## 7. Integrate and qualify

- **7a — review.** Review the integrated diff against the tag and check sensitive paths independently. Run offline Debug/Release tests with live probes disabled and screen for any tests that access the host. Check helper fingerprint and CamKit rules.
- **7b — package.** Verify the strict signatures and hardened runtime of app and helper, the CLI target, file hashes and executable bits before and after extraction. Record exact ZIP hash and component sizes. Do not use `scripts/release.sh` or the release certificate.

## Offline findings

### History queries

`ActivityStore.transitions` evaluates all four conditions in one filter instead of producing four successive arrays. The timestamp cutoff, UUID tie-breaker, retention, disk I/O and redaction are unchanged. The benchmark linked the tag and the changed `ActivityStore` separately against the real Core and PowerWire types (`swiftc -O -wmo`). Invented `StoredTransition` rows covered 15 days and 24 sessions, including timestamp ties. `InMemoryHistoryStorage` was populated before timing. All ordered checksums matched across five alternating process pairs. Medians are microseconds per load/filter/sort call; they exclude file reads and rendering.

| Records / order | Filters | v1.1.0 | Candidate |
| --- | --- | ---: | ---: |
| 200 sorted | None | 85.7 | 67.7 |
| 200 sorted | Session + reason + category | 11.6 | 1.9 |
| 10,000 sorted | None | 6,562 | 4,738 |
| 10,000 sorted | Session | 617 | 156 |
| 10,000 sorted | Session + reason + category | 520 | 98 |
| 10,000 mixed | None | 15,175 | 13,822 |
| 10,000 mixed | Session + reason + category | 567 | 163 |

The mixed, unfiltered timings overlap. For 10,000 rows, the process RSS high-water increase across a single selective query fell from roughly 2.2 MB to 0.1 MB; without filters it stayed around 2.2 MB. This is page-granular benchmark process data, not app footprint or a count of allocations.

### Agent and display work

- Six fixed catalog projections and the activity executable-to-provider mapping are initialized on first use. These bounded indexes retain no user or process data. Live enrollment, settings, observations and installed-provider information are still evaluated separately.
- Each `badgeStates()` reads one timestamp, sorts one task projection and scans receipts once for all providers. Only this invocation shares the data. The 15-second standard and three-poll Orca freshness tests still use inclusive boundaries. Keep a fresh read for independent CLI and window requests, including the Dashboard at the end of a refresh: intervening operations and an expiring sample can otherwise leave the display out of sync. No persistent badge cache.
- No changes to scheduling, power, sensor code or polling frequency. Operation counts are not wakeup or battery measurements.

The Release fixture used the old and new `badgeStates()` bodies with a fixed clock, the real store, 33 catalog providers, synthetic activity and process counts. It compared every resulting badge at elapsed seconds 0, 15, 15.00001, 45, 45.00001 and 300 for each workload (24 comparisons, no differences). Elapsed time here is for the synchronous projection only, not data acquisition, IPC or UI rendering. Each input had a warmup pair, then five alternating pairs of 125 calls per side (50 for 60 rows), with matching checksums. The 60-row case includes 40 idle records, not 60 active holds.

| Stored tasks | v1.1.0 µs | Candidate µs | Median speedup |
| ---: | ---: | ---: | ---: |
| 0 | 3.121 | 1.672 | 1.87× |
| 1 | 52.161 | 5.780 | 9.03× |
| 20 | 766.907 | 34.081 | 22.50× |
| 60 | 2,582.009 | 94.845 | 27.22× |

### Package choices

- Kept existing Release `-O` and stripped linker settings. `actool --optimization space` preserved all 24 rendition identities, including light, dark and tintable variants. Offline comparison of the changed flattened bitmaps and atlas found identical decoded pixels. It did not measure CoreUI load time.
- Recompressed 24 of 27 bundled agent PNGs, changing only the compressed image data. The three others did not get smaller. Original dimensions, non-image chunks and unfiltered RGB/RGBA bytes (including fully transparent pixels) match. The total fell from 577,907 to 506,589 bytes. No runtime decoder, package dependency or build step was added.

### Integrated results

Both local builds used Xcode 27.2, SDK 27.2, minimum macOS 14, arm64, Release, identical path remapping and linker flags, and a private copy of the pinned CamKit checkout in place of the remote dependency. The control and candidate used ad-hoc hardened signatures; the published archive used a certificate. The like-for-like comparison is the last column, not the difference from the published archive.

| Bytes | Published 1.1.0 | Rebuilt control | Candidate | vs. control |
| --- | ---: | ---: | ---: | ---: |
| ZIP | 5,336,344 | 5,314,274 | 5,052,497 | −4.93% |
| Regular files | 8,956,178 | 8,920,018 | 8,667,532 | −2.83% |
| Main executable | 4,835,440 | 4,817,360 | 4,817,664 | +304 bytes |
| Power helper | 716,256 | 698,176 | 698,176 | unchanged |
| Assets.car | 2,493,016 | 2,493,016 | 2,311,544 | −7.28% |
| AppIcon.icns | 68,439 | 68,439 | 68,439 | unchanged |
| Agent PNGs | 577,907 | 577,907 | 506,589 | −12.34% |

The ZIP fell 5.32% versus the distributed file, but 22,070 bytes of that difference were already present in the control. The optimization saved 261,777 ZIP bytes, just short of 5%. The executable did not get smaller. No whole-app 100× claim.

- The offline selection passed in both Debug and Release (177 Core + 54 App tests each). Coverage included projection equivalence, agent state, freshness, history, safety decisions and lease timing. This was not the unrestricted suite. In particular, a QA coordinator's `receiveObservation` can invoke `refresh` and start a real process scan. The new badge fixture supplies a synthetic process snapshot directly instead.
- Seven additional Dashboard rendering tests passed under Release; reviewed the isolated light/dark English active-session images. No live keyboard, VoiceOver, localization walkthrough, sensor or power trials, app launch, helper installation or actual sleep tests. No measurement of app-wide RAM, CPU, wakeups, energy, launch or interaction latency.
- CamKit source and bundle checks, helper version 3 guard, strict deep signatures of app and helper, CLI symlink, bundled skill, minimum OS and architecture passed. All 61 entries matched after extraction in each build. The helper matched the rebuilt control byte-for-byte. All five Shortcuts actions matched after accounting for ordering of input types and numeric metadata pairs. Xcode passed `--optimization space` to the Release asset compiler.
- Local artifact: `build/CamLid-1.1.0-performance-QA.zip`, SHA-256 `21b54c565e2e89ba6a1e37f4989ef5a3226a9a90e8fc32613a572a99263c80e8`. This is an offline QA artifact with the same version/build as the baseline, not a release or an update. Its ad-hoc identity cannot satisfy a helper pin for the release certificate. Do not install it over the signed app.

## Decision rules

Prioritize exact outputs and safety over speed. Aim for ≥5% smaller ZIP, ≥30% lower CPU or time in targeted work, and no repeatable regression above 5% elsewhere. For timing, prefer optimized builds, warmups, five alternating pairs and checksums. A 100× target only makes sense for measured redundant work: even the helper alone exceeds 1% of the original app. Report non-improvements and unavailable checks explicitly. Idle CPU, wakeups, energy and footprint require separate controlled trials, not extrapolation from call counts.
