<!-- SPDX-FileCopyrightText: 2026 Peter Bolin -->
<!-- SPDX-License-Identifier: GPL-3.0-only -->

# Restore Italian translations across SessionSaver & Recovery

**Implementation and verification** · [Bug #52](https://github.com/p20bolin/xed-sessionsaver-plugin/issues/52)

An Italian-speaking user should be able to choose a recovery action, understand its consequences and manage drafts entirely in Italian. English remains the fallback. The same saved session must open under either language with identical choices and data. This plan covers plugin-owned strings, including errors shown to users. Xed, GTK and system services supply their own translations.

## What broke

The audit compared the original code before 9b87a72 with 091521f. [The issue](https://github.com/p20bolin/xed-sessionsaver-plugin/issues/52) records the commands to reproduce it.

| Area | Evidence |
| --- | --- |
| Source | The original dialogs used `_()` for labels such as “Cancel”. The current menus, dialogs and preview hints use English literals. GNU gettext extracted zero messages even when scanning every Vala and C file. |
| Extraction | [POTFILES](../po/POTFILES) names 7 of 24 Vala files. Only the desktop template's Name and Comment produced messages. Adding files alone cannot recover unmarked strings. |
| Catalogs | [LINGUAS](../po/LINGUAS) lists English and Italian. Both ASCII catalogs date from 2021 and pass syntax checks. English has 16 empty translations. Italian has 15 translated entries and one fuzzy entry. Neither covers the current metadata. |
| Metadata | With temporary matching Italian entries, desktop merging emitted localized Name and Comment but skipped Description, which libpeas reads. The identical English Comment masks that omission during extraction. |
| Delivery | Meson defines GETTEXT_PACKAGE and builds and installs catalogs. No explicit plugin domain binding was found. The per-user installer omits catalogs. The GUI harness sets LANG to C.UTF-8. |

The audit used gettext tools on Debian 13. The initial audit could not run Xed. The localization suite now checks lookup in a disposable Xed profile.

## Implementation

The plugin binds its gettext domain at module registration. The [translation workflow](../CONTRIBUTING.md#translating-the-plugin) covers catalog updates and the [test guide](testing.md#translations) describes the automated checks. Real desktop and independent language review remain separate from CI.

## Implementation order

### 1. Make a translated menu work end to end

Follow [Xed's source inventory](https://github.com/linuxmint/xed/blob/master/po/POTFILES.in) and [XApp's GLib gettext setup](https://github.com/linuxmint/xapp/blob/master/po/meson.build). Keep this separately installed plugin's existing project domain and Meson build. [Mint's central translation workflow](https://github.com/linuxmint/cinnamon-translations) and [Cinnamon Spices tooling](https://github.com/linuxmint/cinnamon-spices-applets#translations) serve different distribution channels. Keep translation contributions in this repository.

- Bind the plugin domain and UTF-8 codeset before the first lookup, including preferences opened before activation. Use domain-specific singular, contextual and plural lookup. Inspect generated Vala C to verify the domain and configure extraction keywords accordingly. Leave Xed's default domain and process locale untouched.
- Resolve the configured locale directory for packaged installs and a plugin-owned catalog location for per-user installs. Stage compiled catalogs in the isolated test profile. Verify both install layouts and check removal of plugin-owned files.
- Teach extraction and merging about the libpeas Description key using a method supported on the oldest supported build. Verify Name, Description and Comment independently in the generated plugin and read the displayed name and description through libpeas. Preserve module identifiers and branding.

### 2. Inventory every surface and mark complete messages

| Surface | Include in the review |
| --- | --- |
| Menus, preferences and named layouts | Actions, shortcuts shown as text, titles, buttons, tooltips, accessible names, name conflicts, import and export where present |
| Manager and previews | Columns, state labels, counts, timestamps, empty states, comparison hints and selective revert |
| Recovery and lifecycle | Resume, waiting windows, save guards, conflicts, merge export, close, logout, checkpoint failures and destructive confirmations |
| Privacy and protection | Exclusions, size limits, moving or restoring stores, encryption, keyring, passphrases, vaults, removable drives, shares and remote sources |

Trace displayed errors and status text back to worker code, including C helpers. Review schema summaries and descriptions for extraction. Keep keys, paths, URI schemes, JSON values, error codes, action IDs and test selectors stable. Never translate user text or store localized strings as decision inputs. Keep storage tests independent of GTK and Xed.

Replace sentence fragments with complete format strings so translators can reorder arguments. Use plural forms for counts, context for ambiguous verbs and translator comments for placeholders and safety choices. Preserve mnemonic markers, ellipses and valid markup. Escape dynamic values where markup is interpreted. Check that actions still map to the same response IDs.

### 3. Complete the catalogs

Update the source list and regenerate the template through Meson. Merge both catalogs as UTF-8, preserving credits and reviewing old matches. Generate explicit English translations from the source with `msgen`. Empty entries let gettext skip English when Italian comes later in the language list. Translate every active Italian message and plural form, including metadata and every new surface above. Use “Scarta” for discarding edits and “Recuperati” for recovering work. Use “Ricorda” for the cursor preference and reserve “ripristinare” for restoring an older version. Preserve the name “Restore Tabs” as it appears in Xed’s plugin list. Check accents, mnemonic collisions, truncation and the meaning of irreversible choices in context.

Document extraction, updating, local testing and review in [CONTRIBUTING.md](../CONTRIBUTING.md). Update the [user guide](recovery.md) and [test coverage](testing.md) alongside implementation.

### 4. Prevent recurrence in CI

- Regenerate in a temporary directory. Compare active message IDs, contexts and plurals with the catalogs while ignoring timestamps and line churn. Check source coverage and representative messages from each surface. Flag unmarked literals at known UI calls with reviewed exceptions. A nonempty template alone would pass today's broken build.
- Run `msgfmt --check --check-format` and validate placeholders, markup and mnemonic handling. Fail on missing, fuzzy or empty active Italian translations, including incomplete plurals. Exercise these checks with deliberately broken temporary fixtures.
- Inspect staged package and per-user outputs for the correct domain, compiled English and Italian catalogs and localized plugin keys. Test Description separately from Comment.
- Keep existing English tests deterministic. Add a separate Italian UTF-8 run in [the isolated GUI harness](../tests/gui.py), setting locale variables before launch and provisioning the locale in CI. Check plugin metadata, menus, preferences, manager, preview, a recovery warning and one plural in both forms. Assert actual Italian text and unchanged action outcomes. Verify Xed's own translations remain active. Check English with both `LANGUAGE=en:it` and an unsupported language.
- Register the scenario in the Mint CI matrix and document any new packages. Run the build, storage tests and affected GUI suites, including protected recovery and simulated mounts. Use disposable profiles only. Report desktop and Xed versions, simulated coverage and any untested cases.

## When to close #52

Close the bug after the implementation passes the checks above, the Italian catalog has no gaps against a fresh extraction, and a bilingual review confirms the safety prompts preserve their meaning. Include a cross-locale save and reopen check with synthetic drafts. Record real desktop coverage separately from isolated CI results.
