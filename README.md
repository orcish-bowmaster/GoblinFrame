<p align="center">
  <img src="GoblinFrame.png" alt="GoblinFrame Logo" width="160" height="160" />
</p>

<h1 align="center">GoblinFrame</h1>

<p align="center">
  <strong>Sharper visuals, smoother frame pacing, and zero-regret graphics tuning for World of Warcraft Forever.</strong><br />
  <em>Goblin engineering that squeezes every frame out of Azeroth — with automatic rollback so nothing explodes.</em>
</p>

<p align="center">
  <img src="https://img.shields.io/badge/WoW%20Forever-1.60.1%20(16001)-blue" alt="WoW Forever 1.60.1" />
  <img src="https://img.shields.io/badge/Version-v0.1.0-brightgreen" alt="Version v0.1.0" />
  <img src="https://img.shields.io/badge/License-MIT-yellow" alt="MIT License" />
  <img src="https://img.shields.io/badge/Dependencies-None-lightgrey" alt="Zero Dependencies" />
</p>

---

## Why GoblinFrame?

Blizzard's graphics menu hides dozens of useful visual and performance settings — and tweaking console variables by hand is a great way to lose track of what you changed or accidentally tank your framerate in raids.

**GoblinFrame** gives you one clean, plain-English window (`/gf`) where you can:
- Push scenery, foliage, fog, and sharpening beyond the default slider without washing out Azeroth's atmosphere.
- Run a **1-click FPS Test** to see which preset actually stays smooth on *your* PC — then apply the winner with one click.
- Undo anything, preview changes before applying, or run `/gf uninstall` to put your original settings right back.

---

## Quick Start (30 Seconds)

1. **Install:** Download this repo and copy the inner **`GoblinFrame`** folder (the one containing `GoblinFrame.toc`) into:
   ```text
   World of Warcraft\_forever_\Interface\AddOns\GoblinFrame\
   ```
2. **Open:** Launch or restart **WoW Forever** and type **`/gf`** in chat *(or click GoblinFrame in the Addon Compartment / Blizzard Settings → AddOns)*.
3. **Tune:** Click **`FPS Test`** to benchmark your current setup against all 4 built-in presets, then click **`Apply Recommended`**.

---

## What You Get

### 🎨 Better Visuals, Plain English
- **5-Tier Preset Slider:** `1 - My Settings` · `2 - Performance` · `3 - Balanced` · `4 - Max In-Game` · `5 - Ultra Natural` (rich grass, crisp native sharpening, extended draw/LOD distances, and natural zone fog).
- **9 Plain-English Scenery Sliders:** No cryptic CVar names — every slider moves right for higher quality, left for higher FPS.
- **Raid-Ready Presets:** Built-in tiers 2–5 automatically mirror your **Raid/BG graphics** when *"Separate Raid and Battleground Settings"* is enabled, keep **Projected Textures ON** so ground danger stays visible, and cap **Water Detail ≤ 2** for WoW Forever stability.

### ⚡ Real FPS Testing & Smart Automation
- **5-Stage Target-FPS Test:** Compares your live setup against `Performance`, `Balanced`, `Max In-Game`, and `Ultra Natural` — reporting Average FPS, P99 frame-time FPS, stutter count (>50 ms), and an optional **Uncapped Test** mode to measure headroom above your FPS cap.
- **Single-Setting A/B Cost Test:** Curious whether Shadows or Grass actually cost you FPS? Run an 18-second A/B/A test to measure the real FPS & P99 impact on *your* hardware — the slider badges update with your real numbers.
- **Opt-In Adaptive Target-FPS:** Automatically steps down the least-noticeable settings out of combat if your FPS dips below target, and restores them when headroom returns (pauses automatically in combat and when WoW is in the background).
- **Zone & Map Auto-Switch:** Assign different presets or named profiles to **World**, **City**, **Dungeon**, **Raid**, and **PvP** — or pin a specific map (e.g. Stormwind) to its own setup.
- **Expandable FPS Pill:** Drag it anywhere on screen. Left-click to toggle between compact (`144 FPS`) and expanded (`144 FPS | P95 | P99 | hitches | latency | addon CPU`); right-click to open `/gf`.

### 🛡️ Safe & Reversible by Design
- **Verified Writes & Rollback:** Every change is applied in strict order, read back on the next frame, retried once if the engine overwrites it, and rolled back on failure. Never writes CVars during combat.
- **Protected Original Backup:** Your pre-addon settings are captured once on first use and kept separate from `Save My Settings` — `/gf uninstall` restores that original snapshot.
- **20-Step Undo & Redo** + **Preview Diff** (shows explicit CVar changes before applying) + optional **20-Second Keep-or-Revert** safety timer.
- **Named Profiles & Share Codes:** Save up to 5 full profiles and share them via `GF3:` (full) or `GF2:` (short) strings with a diff preview before importing.

---

## Default Settings & Privacy

GoblinFrame tries to stay out of your way until you opt in:

| Setting | Default | What It Does |
|---|---|---|
| **Remember on Login** | **ON** | Re-applies your last GoblinFrame preset/profile on login so settings persist across restarts. |
| **Mirror Raid CVars** | **ON** | Mirrors built-in tiers 2–5 to `RAID*` CVars if you use Separate Raid/BG Settings. |
| **Protect Settings** | **OFF** *(opt-in)* | Watches for external CVar drift (`CVAR_UPDATE`) and restores your active GoblinFrame profile. Left OFF by default so you can freely edit Blizzard's graphics menu. |
| **20s Keep-or-Revert** | **OFF** *(opt-in)* | Shows a 20-second confirmation bar after large preset/profile changes and auto-reverts if you don't click Keep. |
| **Adaptive Target-FPS** | **OFF** *(opt-in)* | Automatically lowers/raises graphics out of combat to hold your target FPS. |
| **Zone Auto-Switch** | **OFF** *(opt-in)* | Switches presets/profiles when entering World, City, Dungeon, Raid, PvP, or pinned maps. |

- **No network access or tracking:** WoW addons run in a local sandbox. All data stays in your local `WTF/.../SavedVariables/GoblinFrame.lua` (your baselines, up to 5 profiles, undo/redo history, and recent benchmark logs including zone/instance names for your own reference).
- **Opt-in `/gf report`:** Generates a copyable, anonymized technical summary (client build, resolution, API, benchmark numbers, and recent error codes — no character names, realms, guilds, or custom profile names) that *you* choose whether to paste into a GitHub Issue.

---

## Slash Commands

| Command | Action |
|---|---|
| `/gf` or `/goblinframe` | Open or close the GoblinFrame window |
| `/gf test [uncapped]` | Run the 5-stage Target-FPS benchmark (add `uncapped` to temporarily lift FPS cap/VSync) |
| `/gf ab <setting>` | Run an A/B cost test (`shadows`, `viewdist`, `grassdensity`, `particles`, `renderscale`) |
| `/gf stop` | Stop a running FPS test, A/B test, or manual benchmark and restore previous settings |
| `/gf cancel` | Cancel a combat-queued user action |
| `/gf undo` / `/gf redo` | Undo or redo the last graphics change (20-step history) |
| `/gf save` / `/gf restore` | Save current settings to `1 - My Settings`, or restore `1 - My Settings` |
| `/gf export [short]` | Open copyable `GF3:` full export (or `GF2:` short fine-tune export) |
| `/gf import <GF2:...>` | Preview diff and import a short `GF2:` string *(for full `GF3:` strings, use the **Import...** button on Tab 2 since WoW chat limits messages to 255 characters)* |
| `/gf pill` | Toggle the movable FPS / frame-time pill |
| `/gf report` | Open the copyable anonymized diagnostics report for bug reports |
| `/gf bench [label]` | Start/stop a manual 30-second frame-time log (saved to SavedVariables) |
| `/gf logdiag` | Save a full diagnostics CVar snapshot to SavedVariables |
| `/gf uninstall` | Restore your original pre-addon snapshot and disable all auto-apply features *(wait for the chat confirmation before removing the folder)* |

---

## FAQ & Reporting Issues

- **Will this permanently mess up my graphics?**
  No. Run `/gf uninstall` in-game, wait for the chat confirmation that your original settings were restored, and you can safely disable or delete the addon.
- **Which WoW client is supported?**
  Built and tested for **World of Warcraft Forever `1.60.1` (`## Interface: 16001`)**.
- **Found a bug or weird CVar behavior?**
  Type **`/gf report`** in-game, press `Ctrl+C`, and paste it into a [GitHub Issue](https://github.com/orcish-bowmaster/GoblinFrame/issues).

---

<details>
<summary><strong>For Contributors: Architecture &amp; Code Invariants</strong></summary>

GoblinFrame has **zero external library dependencies** and is organized into 5 self-contained modules:

| File | Responsibility |
|---|---|
| `Data.lua` | Ordered CVar schema, `DO_NOT_WRITE` blocklist, and `ALL_BASELINE_CVARS`. |
| `Engine.lua` | Explicit `Engine.STATE` machine (`IDLE`/`APPLYING`/`VERIFYING`/`ROLLING_BACK`), FIFO `criticalQueue` vs. cancellable `userPending`, 3-stage ordered apply/verify/rollback, `applyGen` invalidation, Undo/Redo, Named Profiles, strict case-insensitive `GF3:` allowlist parser, Keep-or-Revert, and `CVAR_UPDATE` drift attribution. |
| `Presets.lua` | 5 built-in tiers driven by native `graphicsQuality` cascading + dynamic `GetGraphicsCVarValueForQualityLevel` queries + Raid mirroring. |
| `Bench.lua` | Explicit `Bench.PHASE` & `Bench.ADAPTIVE_STATE` machines for Target-FPS bench, A/B/A cost testing, dense-stack Adaptive Target-FPS, and Zone/Map switching. |
| `UI.lua` | 3-tab window, Diff/Report/Export popups, preallocated 120-frame ring-buffer FPS Pill, and Blizzard Settings launcher. |

### Core Invariants (Please Preserve in PRs)
1. **Zero `pairs()`** in core logic — always iterate deterministic ordered arrays (`ipairs` / numeric `for`).
2. **Never write `DO_NOT_WRITE` or restart-required CVars** (`gxApi`, `physicsLevel`, `shadowRt`, etc.).
3. **Never write CVars during combat** — defer cleanly via `Engine.criticalQueue` or `Engine.userPending`.
4. **Zero combat taint** — use `hooksecurefunc` only; never replace Blizzard globals.

</details>

---

## Changelog

### `v0.1.0` — Initial Release
- 5-tier preset slider with native quality cascading, Raid CVar mirroring, and Forever safety caps.
- 3-stage verified apply engine with next-frame readback, single retry, automatic rollback, 20-step Undo/Redo, and immutable first-run backup.
- 5-stage Target-FPS benchmark (with optional Uncapped headroom mode and Apply Recommended) + Single-Setting A/B/A cost tester.
- Opt-in Adaptive Target-FPS, World/City/Dungeon/Raid/PvP & per-map switching, up to 5 Named Full Profiles, `GF3:`/`GF2:` sharing with Preview Diff, expandable FPS Pill, and `/gf report`.

---

## License

Released under the [MIT License](LICENSE).
