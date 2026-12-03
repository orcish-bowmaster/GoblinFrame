<p align="center">
  <img src="GoblinFrame.png" alt="GoblinFrame Logo" width="160" height="160" />
</p>

<h1 align="center">GoblinFrame</h1>

<p align="center">
  A graphics and FPS tuner for <strong>World of Warcraft Forever (1.60.1)</strong>.<br />
  <em>Goblin engineering that squeezes extra frames and visuals out of Azeroth, with rollback so nothing blows up.</em>
</p>

<p align="center">
  <img src="https://img.shields.io/badge/WoW%20Forever-1.60.1%20(16001)-blue" alt="WoW Forever 1.60.1" />
  <img src="https://img.shields.io/badge/Version-v0.1.0-brightgreen" alt="Version v0.1.0" />
  <img src="https://img.shields.io/badge/License-MIT-yellow" alt="MIT License" />
  <img src="https://img.shields.io/badge/Dependencies-None-lightgrey" alt="Zero Dependencies" />
</p>

---

## Why I Made This

Blizzard's graphics menu hides a bunch of useful view-distance, grass, fog, and sharpening CVars. Tweaking them by hand with `/console` commands is annoying, and it's way too easy to forget what you changed or hurt your framerate in raids.

**GoblinFrame** puts everything into one `/gf` window so you can:
- Push grass, fog, LOD distance, and sharpening past the default slider without washing out zone atmosphere.
- Run a 1-click **FPS Test** to see which preset actually stays smooth on your PC, then apply the winner.
- Undo changes, preview what's about to change, or run `/gf uninstall` to restore your original settings.

---

## Quick Start

1. Grab **`GoblinFrame-v0.1.0.zip`** from the [Latest Release](https://github.com/orcish-bowmaster/GoblinFrame/releases/latest).
2. Extract the **`GoblinFrame`** folder into:
   ```text
   World of Warcraft\_forever_\Interface\AddOns\
   ```
3. Launch WoW Forever and type **`/gf`** in chat (or open it from the Addon Compartment / Blizzard Settings → AddOns).
4. Stand somewhere scenic, click **`FPS Test`**, wait ~40 seconds, and click **`Apply Recommended`**.

---

## Features

### Visuals & Presets
- **5-Tier Preset Slider:** `1 - My Settings`, `2 - Performance`, `3 - Balanced`, `4 - Max In-Game`, and `5 - Ultra Natural` (richer grass, gentle native sharpening, longer draw/LOD distances, and natural zone fog).
- **9 Scenery Sliders:** Plain-English labels where right = better visuals and left = more FPS.
- **Raid-Friendly Defaults:** Built-in tiers 2-5 mirror your **Raid/BG graphics** if *"Separate Raid and Battleground Settings"* is enabled, keep **Projected Textures ON** so floor mechanics stay visible, and cap **Water Detail at 2** for Forever stability.

### FPS Testing & Automation
- **5-Stage Target-FPS Test:** Benchmarks your current live setup alongside `Performance`, `Balanced`, `Max In-Game`, and `Ultra Natural`. Reports Average FPS, P99-FPS, stutter count (>50 ms), and has an **Uncapped Test** option to check headroom above your FPS cap.
- **Single-Setting A/B Test:** Tests Shadows, View Distance, Grass, Particles, or 85% Render Scale in an 18-second A/B/A run to see what each setting actually costs on your PC. Slider badges update with your measured FPS numbers.
- **Adaptive Target-FPS (opt-in):** Steps down the least noticeable settings out of combat if FPS drops below target, and brings them back up when headroom returns. Pauses during combat and when the game is unfocused.
- **Zone & Map Auto-Switch (opt-in):** Set different presets or custom profiles for **World**, **City**, **Dungeon**, **Raid**, and **PvP**, or pin a specific map (like Stormwind) to its own setup.
- **Borderless FPS Display:** Clean outlined FPS readout in the top-left corner (draggable, no background box). Left-click toggles compact (`165 FPS`) and expanded (`FPS | P95 | P99 | hitches | latency | addon CPU`); right-click opens `/gf`.

### Safety & Recovery
- **Verified Writes & Rollback:** Changes apply in order (master, then panel, then raw CVars), read back on the next frame, retry once if the client overwrites them, and roll back if something fails. Never writes CVars in combat.
- **Protected First-Run Backup:** Your pre-addon settings are saved once on first use and kept separate from `Save My Settings`. Running `/gf uninstall` restores that original snapshot.
- **20-Step Undo & Redo**, **Preview Diff** (lists explicit CVar writes before applying), and an optional **20-Second Keep-or-Revert** timer.
- **Named Profiles & Share Strings:** Save up to 5 full profiles and share them via `GF3:` (full) or `GF2:` (short) strings with a diff preview on import.

---

## Default Settings & Privacy

Nothing aggressive is turned on behind your back:

| Setting | Default | What It Does |
|---|---|---|
| **Remember on Login** | **ON** | Re-applies your last GoblinFrame preset/profile on login. |
| **Mirror Raid CVars** | **ON** | Mirrors built-in tiers 2-5 to `RAID*` CVars when Separate Raid/BG Settings is enabled. |
| **Protect Settings** | **OFF** *(opt-in)* | Watches for external CVar drift (`CVAR_UPDATE`) and restores your active profile. Off by default so Blizzard's graphics menu works normally. |
| **20s Keep-or-Revert** | **OFF** *(opt-in)* | Shows a 20-second confirmation bar after big preset/profile changes and reverts if you don't click Keep. |
| **Adaptive Target-FPS** | **OFF** *(opt-in)* | Automatically steps settings down/up out of combat to hold your target FPS. |
| **Zone Auto-Switch** | **OFF** *(opt-in)* | Switches presets/profiles when entering World, City, Dungeon, Raid, PvP, or pinned maps. |

- **100% local:** WoW addons cannot connect to the internet. Everything stays in `WTF/.../SavedVariables/GoblinFrame.lua` (your baselines, profiles, undo history, and recent benchmark logs).
- **Opt-in `/gf report`:** Generates a copyable technical summary (client build, resolution, API, benchmark numbers, and recent error codes, with no character names, realms, guilds, or custom profile names) if you want to paste it into a GitHub Issue.

---

## Slash Commands

| Command | Action |
|---|---|
| `/gf` or `/goblinframe` | Toggle the GoblinFrame window |
| `/gf test [uncapped]` | Run the 5-stage Target-FPS benchmark (add `uncapped` to lift FPS cap/VSync during the run) |
| `/gf ab <setting>` | Run an A/B cost test (`shadows`, `viewdist`, `grassdensity`, `particles`, `renderscale`) |
| `/gf stop` | Stop a running FPS test, A/B test, or manual benchmark and restore previous settings |
| `/gf cancel` | Cancel a combat-queued user action |
| `/gf undo` / `/gf redo` | Undo or redo the last graphics change (20-step history) |
| `/gf save` / `/gf restore` | Save current settings to `1 - My Settings`, or restore `1 - My Settings` |
| `/gf export [short]` | Open copyable `GF3:` full export (or `GF2:` short fine-tune export) |
| `/gf import <GF2:...>` | Preview diff and import a short `GF2:` string (for full `GF3:` strings, use the **Import...** button on Tab 2 since WoW chat caps at 255 characters) |
| `/gf pill` | Toggle the top-left FPS display |
| `/gf report` | Open the copyable anonymized diagnostics report |
| `/gf bench [label]` | Start/stop a manual 30-second frame-time log (saved to SavedVariables) |
| `/gf logdiag` | Save a full diagnostics CVar snapshot to SavedVariables |
| `/gf uninstall` | Restore your original pre-addon snapshot and disable auto-apply (wait for the chat confirmation before deleting the folder) |

---

## FAQ & Bug Reports

- **Will this permanently mess up my settings?**
  No. Run `/gf uninstall` in-game, wait for the chat confirmation, and you can safely remove the addon.
- **Which WoW version is this for?**
  Built and tested on **World of Warcraft Forever `1.60.1` (`## Interface: 16001`)**.
- **Found a bug?**
  Type **`/gf report`** in-game, copy the output, and open a [GitHub Issue](https://github.com/orcish-bowmaster/GoblinFrame/issues).

---

<details>
<summary><strong>For Contributors: Architecture &amp; Code Notes</strong></summary>

GoblinFrame has **zero external dependencies** and is split into 5 files:

| File | What It Handles |
|---|---|
| `Data.lua` | Ordered CVar schema, `DO_NOT_WRITE` blocklist, and `ALL_BASELINE_CVARS`. |
| `Engine.lua` | `Engine.STATE` machine (`IDLE`/`APPLYING`/`VERIFYING`/`ROLLING_BACK`), FIFO `criticalQueue` vs. cancellable `userPending`, 3-stage apply/verify/rollback, `applyGen` invalidation, Undo/Redo, Named Profiles, case-insensitive `GF3:` allowlist parser, Keep-or-Revert, and `CVAR_UPDATE` drift tracking. |
| `Presets.lua` | 5 built-in tiers using native `graphicsQuality` cascading, dynamic `GetGraphicsCVarValueForQualityLevel` queries, and Raid mirroring. |
| `Bench.lua` | `Bench.PHASE` and `Bench.ADAPTIVE_STATE` machines for Target-FPS bench, A/B/A cost testing, dense-stack Adaptive Target-FPS, and Zone/Map switching. |
| `UI.lua` | 3-tab window, Diff/Report/Export popups, preallocated 120-frame ring-buffer FPS display, and Blizzard Settings launcher. |

### Guidelines for PRs
1. **No `pairs()`** in core logic: always iterate deterministic ordered arrays (`ipairs` or numeric `for`).
2. **Never write `DO_NOT_WRITE` or restart-required CVars** (`gxApi`, `physicsLevel`, `shadowRt`, etc.).
3. **Never write CVars during combat:** defer via `Engine.criticalQueue` or `Engine.userPending`.
4. **No combat taint:** use `hooksecurefunc` only, never replace Blizzard globals.

</details>

---

## Changelog

### `v0.1.0`
- Initial release for WoW Forever `1.60.1` (`16001`).
- 5-tier preset slider with native quality cascading, Raid CVar mirroring, and Forever stability caps.
- 3-stage verified apply engine with next-frame readback, single retry, automatic rollback, 20-step Undo/Redo, and first-run backup.
- 5-stage Target-FPS benchmark (with Uncapped mode and Apply Recommended) plus Single-Setting A/B cost tester.
- Opt-in Adaptive Target-FPS, World/City/Dungeon/Raid/PvP and per-map switching, up to 5 Named Full Profiles, `GF3:`/`GF2:` sharing with Preview Diff, borderless top-left FPS display, and `/gf report`.

---

## License

Released under the [MIT License](LICENSE).
