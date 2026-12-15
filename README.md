# ProfessionHub

A guild profession addon for **WoW: Forever** (client 1.60.1, `## Interface: 16001`).

- **Missing recipes** for any of your characters, with where to get them (trainer, vendor, drop, quest) and waypoints
- **Leveling route** to 300: fewest crafts or cheapest (prices from Goldwright → Auctionator → vendor)
- **Known recipes** of one character, all your characters, or the whole guild, with search
- **Guild sync**: guildmates with ProfessionHub share professions, recipes and cooldowns automatically
- **Guild requests**: ask the guild for a craft, crafters take it, you mark it done
- **Guild bank needs**: officers list what the bank collects; item tooltips and a "what can I deposit" view
- **Discord board** (optional companion): open requests, bank needs and who-can-craft, kept up to date in a channel
- **Reputation**: what each vendor asks (seen at the vendor, or from the recipe), next to your own standing
- **Craft Exchange** (optional): when it is installed, send a route to its shopping lists, Alt-click recipes, requests
  and bank needs into lists, and open ProfessionHub from its crafting window. Neither addon needs the other.

## Install

1. Download **`Install-ProfessionHub.cmd`** from the [latest release](../../releases/latest) and double-click it
   (Windows may warn about a downloaded script: *More info → Run anyway*).
2. It finds your `_forever_` folder, installs the newest version and offers an *Update ProfessionHub* desktop shortcut.
   Run it again any time to update; the game also tells you when a guildmate has a newer version.

**Manual install:** download `ProfessionHub-<version>.zip` from the release and copy its `ProfessionHub` folder into
`World of Warcraft\_forever_\Interface\AddOns`.

## Use

| Command | |
|---|---|
| `/ph` | your professions window (Missing, Route, Known) |
| `/ph guild` | Guild window: Requests and Bank needs (also opens at the guild bank) |
| `/ph who <recipe>` | who in the guild can craft it |
| `/ph bank import` | officers: add the guild's accepted-items list |
| `/ph gm` | Guild Master: request expiry, open requests per player, ranks that edit bank needs |
| `/ph cx on\|off` | link with Craft Exchange when both are installed (on by default) |
| `/ph help` | all commands |

The minimap bag icon opens the Guild window (left-click) or your professions (right-click).

## Development

```
ProfessionHub/        the addon (deployed as-is)
  Core/               data, scanning, sync protocol, guild requests and bank needs (no UI code)
  UI/                 windows; only draw what Core returns
  Data/               embedded recipe, source, NPC and item data; BankList.lua is generated
installer/            Install-ProfessionHub.cmd (batch/PowerShell hybrid, updates from GitHub Releases)
companion/            Discord webhook board (Python, standard library only)
tools/
  check.ps1           TOC and file checks (run before every deploy)
  deploy.ps1          copy the addon into the local game
  release.ps1         build dist/release: the zip and the installer for a GitHub release
  offline/            Lua 5.1 test harness (lupa): window builds, a fake guild for sync and request tests
  banklist/           the guild bank's accepted-items list and its generator
```

Tests (need `pip install lupa`):

```
python tools/offline/sync_test.py
python tools/offline/guild_test.py
```

Window, route and Craft Exchange checks run against a SavedVariables file (with `OFFLINE_EXTRA` for extra Lua checks):

```
OFFLINE_EXTRA=tools/offline/cx_test.lua python tools/offline/run.py <ProfessionHub.lua> <skillLine> cheapest
```

### Other addons

ProfessionHub publishes `ProfessionHubAPI` (`Core/API.lua`): `GetRecipeSources`, `GetNotSold`, `OpenWindow`,
`CloseWindow`, `IsWindowShown`, `GetRoute`, `GetMissing`. All return copies and never error; `version` only goes up
on breaking changes. It calls other addons only through their public APIs and never depends on them.

### Branches and releases

- `main` is the released, working version. Nothing is committed to it directly.
- New work happens on a branch (`feat/…`, `fix/…`, `docs/…`), tested offline and in game, then merged into `main`.
- A release: bump `## Version` in `ProfessionHub/ProfessionHub.toc`, merge to `main`, tag `vX.Y.Z`,
  run `tools/release.ps1`, and attach `ProfessionHub-X.Y.Z.zip` to a GitHub release with that tag.
  Installers pick up the new release automatically.

## Credits and license

ProfessionHub is free software under the **GNU GPL v3** (see `LICENSE`).
It builds on [Guild Forge](https://github.com/TheFrosty02/GuildForge) (Unlicense) and [ProfessionsForever](https://github.com/ThreeLightsInTheDark/ProfessionsForever) (GPL v3),
with recipe source data from ForeverDB.net; details in `ProfessionHub/NOTICE.txt`.
