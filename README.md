<p align="center">
  <img src="docs/readme/brand/goblinframe-banner.png" width="100%" alt="GoblinFrame, verified graphics and FPS tuner for World of Warcraft Forever">
</p>

<p align="center">
  <b>A graphics and FPS tuner for World of Warcraft Forever that proves every setting stuck, and rolls back if it did not.</b><br>
  Push foliage, draw distance, fog and native sharpening past the default slider without washing out Azeroth.<br>
  One click benchmarks five tiers in place and tells you which one actually stays smooth on your PC.<br>
  Pure Lua, zero dependencies, and a protected first-run backup for clean uninstall.
</p>

<p align="center">
  <img src="docs/readme/brand/badge-client.svg" alt="client: WoW Forever 1.60.1 (16001)">
  <img src="docs/readme/brand/badge-version.svg" alt="version: v0.1.0">
  <img src="docs/readme/brand/badge-deps.svg" alt="dependencies: zero (pure Lua)">
  <br>
  <img src="docs/readme/brand/badge-presets.svg" alt="presets: 5 tiers + Raid mirror">
  <img src="docs/readme/brand/badge-safety.svg" alt="engine: 3-stage verify + rollback">
  <img src="docs/readme/brand/badge-license.svg" alt="license: MIT">
</p>

<p align="center">
  <a href="https://github.com/orcish-bowmaster/GoblinFrame/releases/latest"><img src="docs/readme/brand/download.svg" alt="Download GoblinFrame v0.1.0"></a>
</p>

<p align="center">
  <a href="#live-in-stormwind">Live UI</a> ·
  <a href="#presets-and-scenery">Presets</a> ·
  <a href="#real-fps-benchmarks">Benchmarks</a> ·
  <a href="#automation-and-profiles">Automation</a> ·
  <a href="#safety-and-defaults">Safety</a> ·
  <a href="#get-goblinframe">Get it</a>
</p>

<br>

<p align="center">
  <img src="docs/readme/goblinframe-ui.png" width="680" alt="GoblinFrame /gf window running live on WoW Forever 1.60.1, showing the 5-tier preset slider, 9 plain-English scenery sliders, and a completed 5-stage FPS Test">
</p>

<p align="center"><sub>Captured live on WoW Forever 1.60.1 (1920 x 1200). The 5-stage FPS Test measured 281 Avg (200 P99-FPS) on Performance down to 166 Avg (111 P99-FPS) on Ultra Natural with 0 hitches.</sub></p>

In GoblinFrame, every preset and slider change goes through a 3-stage transaction engine: master quality first, then panel controls, then raw CVars. Every write is read back immediately and checked again on the next frame. If the client overwrites a setting late, GoblinFrame retries once; if a write is rejected, it rolls back to the snapshot it took a moment earlier. Nothing is ever written during combat.

| | | |
|---|---|---|
| **5** built-in tiers from `My Settings` and `Performance` up to `Ultra Natural`, with automatic Raid/BG mirroring | **9** plain-English scenery sliders where right is always higher quality and left is higher FPS | **5-stage** 1-click FPS Test reporting Avg FPS, P99-FPS, hitches (>50 ms), and a Recommended pick |
| **20-step** Undo and Redo history, explicit Preview Diff popups, and an opt-in 20s Keep-or-Revert bar | **5** context auto-switch rules (World, City, Dungeon, Raid, PvP) plus per-map pins and 5 named profiles | **0** external libraries, **0** combat taint, **0** network calls, and an immutable first-run backup |

## Live in Stormwind

Type **`/gf`** (or click **GoblinFrame** in the Addon Compartment or Blizzard Settings -> AddOns) to open the 3-tab window:

- **1. Graphics:** The 5-tier preset slider, Mirror Raid toggle, Preview Diff button, 9 scenery sliders with FPS cost tags, and the Target-FPS Test results panel with a 1-click **Apply Recommended** button.
- **2. Zones & Profiles:** Auto-switch rules for World, City, Dungeon, Raid, and PvP, current-map pinning, up to 5 named full profiles, `GF3:`/`GF2:` export and import, and the live `CVAR_UPDATE` drift log.
- **3. Advanced & Adaptive:** Opt-in Adaptive Target-FPS, the Single-Setting A/B Cost Tester, curated static controls (Render Scale, Resample/FSR 1.0, Anti-Aliasing, Shadows, Particles, Foreground/Background FPS caps, VSync), a Changed CVars viewer, and the opt-in **Copy Report** button.

## Presets and scenery

Built-in tiers 2 through 5 drive Blizzard's native `graphicsQuality` cascade in Stage 1, query `GetGraphicsCVarValueForQualityLevel` dynamically when exposed by the client in Stage 2, and layer GoblinFrame's own safety and visual overrides in Stage 3:

| Tier | What it sets |
|---|---|
| **1 - My Settings** | Your editable personal baseline (captured automatically on first run, updated when you click `Save My Settings`). |
| **2 - Performance** | Native Quality Level 5, Projected Textures ON, Water Detail capped at 2. |
| **3 - Balanced** | Native Quality Level 7, Projected Textures ON, Water Detail capped at 2. |
| **4 - Max In-Game** | Native Quality Level 9, Projected Textures ON, Water Detail capped at 2, sharpening off. |
| **5 - Ultra Natural** | Native Quality Level 9 plus extended grass (`128` density / `480 yd`), extended prop/terrain/building LODs, natural zone fog (`farclip 10000` / `horizonStart 4000`), and gentle native sharpening (`55%`). |

When **Separate Raid and Battleground Settings** is enabled in WoW, built-in tiers 2 through 5 mirror the matching `RAID*` CVars automatically so your instance settings do not go stale. Ground-danger telegraphs (`projectedTextures = 1`) stay on in every built-in tier, and `waterDetail` is capped at `2` for WoW Forever renderer stability.

## Real FPS benchmarks

- **5-Stage Target-FPS Test (`/gf test`):** Samples your live setup alongside `Performance`, `Balanced`, `Max In-Game`, and `Ultra Natural` (~40 seconds total), then restores your exact pre-test settings. Turn on **Uncapped Test** (or run `/gf test uncapped`) to temporarily disable your FPS cap and VSync so presets do not falsely tie at the cap.
- **Single-Setting A/B Cost Test (`/gf ab <setting>`):** Runs an 18-second Baseline -> Candidate -> Baseline sandwich for Shadows, View Distance, Grass, Particles, or 85% Render Scale. Flags results that fall inside run-to-run noise, and replaces the static `[Low]`/`[Med]`/`[High]` tags on Tab 1 with the real FPS delta measured on your PC.
- **Borderless FPS Display (`/gf pill`):** Draggable outlined text in the top-left corner with no background box. Left-click toggles compact (`165 FPS`) and expanded (`FPS | P95 | P99 | hitches | latency | addon CPU`); right-click toggles `/gf`.

## Automation and profiles

- **Zone & Map Auto-Switch (opt-in):** Assign any built-in tier or named profile to **World**, **City**, **Dungeon**, **Raid**, and **PvP**, or pin a specific map (such as Stormwind City) to override its category.
- **Adaptive Target-FPS (opt-in):** Watches framerate out of combat on a 2-second ticker with hysteresis. If FPS stays below target, it steps down the least noticeable settings one at a time (Grass -> Grass Range -> Props -> Shadows -> View Distance -> Render Scale 85%) up to your chosen floor, and restores them when headroom returns. Pauses automatically in combat and when WoW is unfocused.
- **Named Profiles & Share Codes:** Save up to 5 full profiles and export them as `GF3:` (full profile) or `GF2:` (short scenery string). Imports run through a strict case-insensitive allowlist, clamp values to safe ranges, and show a **Preview Diff** before writing.

## Safety and defaults

Nothing aggressive is turned on behind your back:

| Setting | Default | Behavior |
|---|---|---|
| **Remember on Login** | **ON** | Re-applies your last GoblinFrame preset or profile on login. |
| **Mirror Raid CVars** | **ON** | Mirrors built-in tiers 2-5 to `RAID*` CVars when Separate Raid/BG Settings is enabled. |
| **Protect Settings** | **OFF** (opt-in) | Watches `CVAR_UPDATE` for external drift and restores your active profile. Off by default so Blizzard's graphics menu works normally. |
| **20s Keep-or-Revert** | **OFF** (opt-in) | Shows a 20-second confirmation bar after large preset or profile changes and reverts if not confirmed. |
| **Adaptive Target-FPS** | **OFF** (opt-in) | Steps graphics down/up out of combat to hold your target FPS. |
| **Zone Auto-Switch** | **OFF** (opt-in) | Switches presets or profiles automatically by zone or pinned map. |

- **Immutable first-run backup:** Your original pre-addon settings are saved once on first use and kept separate from `Save My Settings`. Run **`/gf uninstall`**, wait for the chat confirmation, and you can safely disable or delete the addon.
- **100% local:** WoW addons cannot connect to the internet. All data stays in `WTF/.../SavedVariables/GoblinFrame.lua`.
- **Opt-in bug reports (`/gf report`):** Copies a structured technical summary (client build, resolution, graphics API, benchmark numbers, and recent engine errors, with no character names, realms, guilds, or custom profile names) that you can paste into a [GitHub Issue](https://github.com/orcish-bowmaster/GoblinFrame/issues).

## The GoblinWorks family

GoblinFrame is part of **GoblinWorks**, a suite of lightweight, zero-dependency addons built specifically for **WoW Forever (`1.60.1`)**:

<p align="center">
  <img src="docs/readme/brand/goblinworks-family.png" width="100%" alt="The GoblinWorks addon family for World of Warcraft Forever">
</p>

- [**GoblinFrame**](https://github.com/orcish-bowmaster/GoblinFrame) (`/gf`) - Graphics & FPS tuner with 5 tiers, 1-click FPS benchmarks, and safe rollback.
- [**GoblinStacks**](https://github.com/orcish-bowmaster/GoblinStacks) (`/gstacks`) - Consumable checklists, bags/bank tooltips, 1-click vendor restock, and native AH sync.
- [**GoblinExpress**](https://github.com/orcish-bowmaster/GoblinExpress) (`/gexpress`) - Smart mailbox Open All, Gold Only looting, alt routing, and COD protection.
- [**GoblinIntel**](https://github.com/orcish-bowmaster/GoblinIntel) (`/gintel`) - Live open-world combat bar, spell icon sequence, idle vs move gaps, and XP grind timer.
- [**GoblinProbe**](https://github.com/orcish-bowmaster/GoblinProbe) (`/gprobe`) - Per-addon CPU/hitch profiler, memory leak tracker, and anonymized Lua error reports.

## Get GoblinFrame

Built and tested for **World of Warcraft Forever `1.60.1` (`## Interface: 16001`)**.

1. Download **`GoblinFrame-v0.1.0.zip`** from the [Latest Release](https://github.com/orcish-bowmaster/GoblinFrame/releases/latest).
2. Extract the **`GoblinFrame`** folder into:
   ```text
   World of Warcraft\_forever_\Interface\AddOns\
   ```
3. Launch or restart WoW Forever and type **`/gf`** in chat.

<details>
<summary><strong>Slash command reference</strong></summary>

| Command | Action |
|---|---|
| `/gf` or `/goblinframe` | Toggle the GoblinFrame window |
| `/gf test [uncapped]` | Run the 5-stage Target-FPS benchmark (`uncapped` lifts FPS cap/VSync during sampling) |
| `/gf ab <setting>` | Run an A/B cost test (`shadows`, `viewdist`, `grassdensity`, `particles`, `renderscale`) |
| `/gf stop` | Stop any running test or benchmark and restore previous settings |
| `/gf cancel` | Cancel a combat-queued user action |
| `/gf undo` / `/gf redo` | Undo or redo the last graphics change (20-step history) |
| `/gf save` / `/gf restore` | Save current settings to `1 - My Settings`, or restore `1 - My Settings` |
| `/gf export [short]` | Open copyable `GF3:` full export (or `GF2:` short scenery export) |
| `/gf import <GF2:...>` | Preview diff and import a short `GF2:` string (use Tab 2's **Import...** button for full `GF3:` strings, since WoW chat caps at 255 characters) |
| `/gf pill` | Toggle the top-left FPS display |
| `/gf report` | Open the copyable anonymized diagnostics report |
| `/gf bench [label]` | Start/stop a manual 30-second frame-time log |
| `/gf logdiag` | Save a full diagnostics CVar snapshot to SavedVariables |
| `/gf uninstall` | Restore your original pre-addon snapshot and disable auto-apply |

</details>

<details>
<summary><strong>How the code is organised (for contributors)</strong></summary>

GoblinFrame has zero external dependencies and is split into 5 files under `GoblinFrame/`:

| File | Responsibility |
|---|---|
| `Data.lua` | Ordered CVar schema, `DO_NOT_WRITE` blocklist, and `ALL_BASELINE_CVARS`. |
| `Engine.lua` | Explicit `Engine.STATE` machine (`IDLE`/`APPLYING`/`VERIFYING`/`ROLLING_BACK`), FIFO `criticalQueue` vs. cancellable `userPending`, 3-stage apply/verify/rollback, `applyGen` invalidation, Undo/Redo, Named Profiles, case-insensitive `GF3:` allowlist parser, Keep-or-Revert, and `CVAR_UPDATE` drift attribution. |
| `Presets.lua` | 5 built-in tiers using native `graphicsQuality` cascading, dynamic `GetGraphicsCVarValueForQualityLevel` queries, and Raid mirroring. |
| `Bench.lua` | Explicit `Bench.PHASE` and `Bench.ADAPTIVE_STATE` machines for Target-FPS bench, A/B/A cost testing, dense-stack Adaptive Target-FPS, and Zone/Map switching. |
| `UI.lua` | 3-tab window, auto-sizing buttons, Diff/Report/Export popups, preallocated 120-frame ring-buffer FPS display, and Blizzard Settings launcher. |

**Invariants to preserve in PRs:**
1. Zero `pairs()` in core logic: always iterate deterministic ordered arrays (`ipairs` or numeric `for`).
2. Never write `DO_NOT_WRITE` or restart-required CVars (`gxApi`, `physicsLevel`, `shadowRt`, etc.).
3. Never write CVars during combat: defer via `Engine.criticalQueue` or `Engine.userPending`.
4. Zero combat taint: use `hooksecurefunc` only, never replace Blizzard globals.

</details>

## License

Released under the [MIT License](LICENSE).
