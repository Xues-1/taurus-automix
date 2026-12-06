# AUTOMIX_ENGINE_SPEC.md — Taurus Smart AutoMix Engine

> **Coexistence Rule:** This file sits in the root of `https://gitlab.com/taurustweak/taurus` **alongside** Taurus's upstream `AGENTS.md` and `.agents/skills/spotipw-code-notes/`. Read and follow Taurus's upstream `AGENTS.md` and code notes first; treat this spec as the authoritative blueprint for the Smart AutoMix Engine feature.

---

## 1. Mission & Engineering Bar
Build a **production-grade Smart AutoMix Engine** inside Taurus—not a random shuffle or passive flag flip.

1. **Reliable Player & Metadata Bridge:** Fix `Playback controls: waiting for the player` and reliably inspect Spotify's active playback controller, server/local transition plans, beat-matchability, BPM/tempo, key, energy, and playback context.
2. **Transition-Graph Queue Engine:** Score upcoming tracks in the active queue as a transition compatibility graph and compute an optimal playback order (greedy lookahead / weighted pathfinding) so AutoMix-eligible pairs sit back-to-back.
3. **Non-Destructive Queue-Only Shuffling (Strict):** Only reorder the **active playback queue** for the current session. Never mutate, sort, or alter the user's saved playlist or album track order.
4. **Insufficient Songs / Low-Mixability Guardrail:** Before smart-shuffling, check eligible queue length and pair mixability. If a playlist, album, or queue has too few tracks (e.g., `< 3` remaining/eligible songs) or cannot meet a viable AutoMix threshold, show a native prompt explaining why and offering a one-tap fallback to **Crossfade** (or continuing unchanged).
5. **Native UIKit + Liquid Glass UI:** Match Taurus's native settings architecture and iOS 26+ `UIGlassEffect` / Apple HIG rules (with clean pre-iOS 26 fallbacks) for any new engine controls, telemetry rows, or fallback prompts.
6. **Target Outcome:** Reach **50%+ beat-matched AutoMix transitions** (vs. crossfade fallback) on eligible playlists, albums, and queues, verified via live session telemetry in `Transition details`.

---

## 2. Local Decrypted Spotify IPA (`ipa/`)
- The user provides a decrypted Spotify `.ipa` matching Taurus's current target version inside the gitignored `ipa/` folder.
- **Git Hygiene:** Confirm `ipa/` is gitignored and never stage or commit `.ipa` files or unpacked binaries.
- **Static Inspection First:** Unpack a working copy outside the repo (e.g., `/tmp/spotify_inspect`) and inspect `Payload/Spotify.app/Spotify` and embedded frameworks using `dsdump`, `otool`, `nm`, `strings`, or **REA** (when binary evidence is needed) to verify exact Spotify classes, protocols, and selectors before writing hooks.
- **Packaging:** Use Taurus's `Makefile` (`make release` / `cyan` injection) against the `.ipa` in `ipa/`.

---

## 3. Agent Skills — Audit & Enable Before Installing
Taurus already bundles 6 skills in `.agents/skills/` (`spotipw-code-notes`, `liquid-glass`, `apple-hig`, `apple-design`, `review-animations`, `animation-vocabulary`). **Keep and use all 6.** Do not install duplicate Liquid Glass, Apple HIG, or SwiftUI-only skills.

### A. Check Existing Local & Global Installs First
Before downloading anything, inspect:
- Workspace: `.agents/skills/`
- Antigravity Global (1-level scan): `~/.gemini/config/skills/`
- Shared / Other Local Agents: `~/.agents/skills/`, `~/.gemini/skills/`, `~/.gemini/antigravity/skills/`, `~/.claude/skills/`
- CLI / MCP tools: `which rea`, `rea doctor` (only if REA is installed but not connected), and active MCP servers.

**Rule:** If a required skill (such as `reverse-engineer-anything` / REA) already exists on the machine, **enable or symlink the exact folder containing `SKILL.md`** into `.agents/skills/` or `~/.gemini/config/skills/` instead of reinstalling. Remember Antigravity scans global skills only **one level deep** (`<skill-name>/SKILL.md`).

### B. Targeted Engineering Add-Ons (Install Only If Missing, With User Approval)
Keep total added skills lean to protect context quality:
1. **`theos-logos-safety` (Local Custom Skill):** Confirm `.agents/skills/theos-logos-safety/SKILL.md` is present for safe Objective-C runtime hooks.
2. **`uikit-max`** (`https://github.com/tornikegomareli/UIKit-Agent-Skill`):
   - Modern UIKit (iOS 13–26), `UIGlassEffect`, `updateProperties()`, and version-gated fallbacks.
   - Install if absent: `npx skills add https://github.com/tornikegomareli/UIKit-Agent-Skill --skill uikit-max -a antigravity`
3. **`systematic-debugging`** (`https://github.com/obra/superpowers`, `skills/systematic-debugging`):
   - Enforces root-cause tracing and condition-based waiting instead of symptom patching.
4. **Cherry-Picked `CharlesWiltgen/Axiom` Folders Only (Do NOT install all 289 skills):**
   - Copy/enable only `axiom-codex/skills/axiom-uikit`, `axiom-codex/skills/axiom-analyze-crash`, and `axiom-codex/skills/axiom-audit-memory` (plus Axiom's media/audio skill if present in the repo catalog).
5. **`reverse-engineer-anything` (REA)** (`https://github.com/morluto/rea`):
   - Check if already installed/registered first. Use **only** for inspecting the decrypted Spotify `.ipa` binary—use standard repo tools for Taurus's own source code.

---

## 4. Known Live Diagnostics & FLEX Collaboration
Observed live device state:
- Spotify server config sends `core-automix.automix_enabled = false`, `ios-feature-settings.automix_enabled = false`, and `playback-settings.use_playback_settings_crossfade = true`.
- `Transition details` reports `Playback controls: waiting for the player` and `Spotify has supplied no transition metadata for this song` -> `Next transition • 8 s crossfade (no Spotify plan)`.

**FLEX + iPhone Mirroring Protocol:**
- Taurus includes **FLEX** natively and the user has **iPhone Mirroring** active on macOS.
- When static inspection of Taurus + `/tmp/spotify_inspect` cannot confirm live heap instances, active player singletons, or server transition payloads, pause and give the user **exact step-by-step FLEX instructions** so they can send back screenshots or copied dumps.

---

## 5. Target Modular Engine Architecture
Keep existing hook files clean and split new logic into dedicated modules:
- **`AutoMixPlayerBridge`:** Reliable player attachment, lifecycle observers, and non-destructive active queue read/write hooks.
- **`AutoMixMetadataProvider`:** Extracts and caches server transition plans, beat-matchability flags, BPM/tempo, key, and energy signals.
- **`AutoMixQueueEngine`:**
  - Runs minimum-track and mixability pre-flight checks -> returns `InsufficientTracks` / `LowMixability` to trigger the Crossfade Fallback Prompt.
  - Otherwise computes a transition-graph path over the upcoming active queue to maximize AutoMix-eligible back-to-back transitions.
- **`AutoMixTelemetry`:** Tracks session AutoMix vs. Crossfade counts, hit rate %, and last shuffle status inside `Transition details`.
- **Settings & Fallback UI:** Native Taurus settings controls + Liquid Glass-compliant insufficient-songs Crossfade fallback alert/sheet.

---

## 6. Phased Execution Gates
- **Phase 0 (Setup & Skill Audit):** Verify GitLab upstream, branch `feat/smart-automix-engine`, toolchain (Theos, `cyan`, Xcode CLT, `dsdump`/`otool`/`nm`/`strings`), `ipa/` decrypted Spotify `.ipa`, and skill audit (enable existing before installing missing).
- **Phase 1 (Read-Only Audit):** Map Taurus's upstream `AGENTS.md`, `spotipw-code-notes`, settings/hooks, and `Crossfade.x` + statically inspect the decrypted Spotify `.ipa` + request targeted FLEX captures for runtime unknowns.
- **Phase 2 (`/plan` Approval):** Deliver a concrete implementation plan (root causes, scoring math, guardrail UX, exact files) and wait for explicit approval before editing code.
- **Phase 3 (Implementation):** Build modular engine components, wire into `Apply to current playback` / context start / `Transition details`, and follow `theos-logos-safety` and `uikit-max`.
- **Phase 4 (Build & Live Verify):** Build via `make release` against `ipa/` and provide an iPhone Mirroring + FLEX test checklist (player attachment, short-playlist Crossfade prompt, full-playlist non-destructive queue shuffle hitting 50%+ AutoMix, Liquid Glass check).