# GTNH-OC-Progs

OpenComputers power-grid automation for GregTech: New Horizons, with signed
over-the-network updates. Written by Claude (Anthropic), directed by DestroOmega.

| Program | What it runs | Box |
|---|---|---|
| **Colossus** | Grid master: supercapacitor monitoring, auto start/stop of nodes, UI | `/usr/bin/colossus` |
| **Skala** | Fission reactor + turbines/heat exchangers | `/usr/bin/skala.lua` |
| **Vulcan** | DEHP node (headless) | `/usr/bin/vulcan.lua` |
| **Prometheus** | IC2 EU reactor node | `/usr/bin/prometheus.lua` |
| **Icarus** | Large gas turbine node | `/usr/bin/icarus.lua` |
| **Asgard** | Update server: fetches releases from this repo, serves them | rc service, on the box with the internet card |
| **Bifrost** | Updater/installer on every box | `/usr/bin/bifrost.lua` |
| **Mimir** | Reader for wikis (GTNH wiki, Wikipedia) and GitHub repos, with formatted READMEs and followable links; needs an internet card. `mimir test` checks which sites the box can reach | `bifrost install mimir`, then `mimir` |
| **Muninn** | ME deliveries: `muninn send 64 Steel Ingot ebf1` sends items from ME to a machine, `muninn back ebf1` returns them. Each machine needs a transposer touching its input and an ME interface (with an adapter + Database Upgrade on the interface); `muninn add` sets a spot up. `muninn serve` takes requests from other boxes | `bifrost install muninn`, then `muninn` |
| **Courier** | Drone hauling: `courier haul ore_out smelter` empties one chest into another, trip after trip, routing over (or around) obstacles and charging when low. Stops are labelled waypoint blocks with the chest on top; `courier flash` makes the drone EEPROM | `bifrost install courier`, then `courier` |
| **Holo** | 3D colour map of your base on a hologram projector (tier 2 for colour): `holo map` surveys 64x64 blocks around a geolyzer (about 4 min) and shows it; `holo show` redraws it; `holo cog` / `holo atom` are spinning decorations | `bifrost install holo`, then `holo` |
| **Huginn** | Dev scout: lists every component and what it can do (ME, EnderIO, chests). Read-only, not in releases | copy by hand; `huginn`, report in `/home/huginn.txt` |

Tested headlessly against an OpenOS mock (`_tests/`); see the `REVIEW-*.md`
files for what was and wasn't verified in-game.

## How updates work

1. You change code, run `python tools/release.py`, and push.
2. **Asgard** (every 30 min, or `rc asgard check`) downloads the new
   `manifest.lua`, checks its signature, caches the changed files, and
   sounds the **Gjallarhorn**: a beacon listing each package's version.
3. **Bifrost** on each box compares only *its own* packages. If one is newer
   it downloads the files in the background and **Heimdall** checks them:
   the manifest's HMAC-SHA256 signature against the key on the box, then
   every file's SHA-256 against the manifest. Nothing unsigned is installed.
4. When the program is **idle** (reactor/engine off, nothing queued), it asks
   Asgard for the **update slot**. Only one box on the whole network updates
   at a time, and none while Colossus says the grid needs its nodes ("hold").
5. The program tells Colossus it's going into maintenance (no LOST alert, no
   auto-start), stops cleanly, Bifrost installs, and the program restarts
   **with the same mode and SCRAM state** (a real reboot still latches BOOT
   SCRAM).
6. The new version must run healthy for 20 seconds. If it stops or crashes
   first, Bifrost puts the old version back, marks the new one bad on that
   box, and restarts the old one.

Per-box settings (node ID, component addresses, thresholds) live in
`/etc/<program>/node.cfg`, so updates never overwrite them.

## Publishing a release (on your PC)

Needs Python 3.

```
python tools\release.py keygen     (once: creates %USERPROFILE%\.gtnh-oc-progs\signing.key)
python tools\release.py            (after every change: re-signs, bumps changed packages)
python tools\release.py check      (optional: verify manifest.lua matches the files)
python tools\release.py --major colossus   (a release where Colossus goes 7.3 -> 8.0)
```

Versions read `major.minor`. Every release that changes a package raises
its minor number on its own; use `--major <pkg> [more]` when you decide a
change is big enough. (Inside, Bifrost still compares a plain counter, so
older boxes keep updating fine.)

Then commit and push `manifest.lua`, `tools/release-state.json`, `dist/` and
your changes. **Never commit the key**: it's stored outside the repo and is
in `.gitignore` anyway.

## First-time setup in game

**On the box with the internet card (Colossus):**

```
wget https://raw.githubusercontent.com/DestroOmega/GTNH-OC-Progs/main/dist/bifrost-boot.lua /home/bifrost-boot.lua
/home/bifrost-boot.lua asgard --github      (asks for the key once; paste it)
rc asgard start
rc asgard status                            (shows the release after a few seconds)
bifrost install colossus                    (adopts the existing Colossus)
reboot
```

**On every other box:** copy `/home/bifrost-boot.lua` onto a floppy on the
Colossus box, carry it over, then:

```
/mnt/<floppy>/bifrost-boot.lua skala        (or vulcan / prometheus / icarus)
reboot
```

**On a box that isn't on Asgard's network** (for example a standalone Mímir
terminal): give it an internet card and install straight from GitHub. The
signature is still checked, so it needs the key like every other box:

```
wget https://raw.githubusercontent.com/DestroOmega/GTNH-OC-Progs/main/dist/bifrost-boot.lua /home/bifrost-boot.lua
/home/bifrost-boot.lua mimir --github       (first install; asks for the key once)
bifrost install mimir --github              (later: update by hand)
```

Such a box never updates on its own: automatic updates only come from
Asgard. Run `bifrost install <pkg> --github` again whenever you want the
newest release.

Install prints the settings it carried over from the old copy into
`node.cfg`; check the node ID is right. It also switches `/home/.shrc` to
`bifrost run <program>` (old file kept as `.shrc.bak`) and disables matching
lines in `/home/autorun.lua`.

## Commands

| Command | |
|---|---|
| `bifrost status` | installed versions, rolled-back versions, recent log |
| `bifrost install <pkg>` | install/adopt a package from Asgard |
| `bifrost install <pkg> --github` | same, straight from GitHub (boxes off Asgard's network; needs an internet card) |
| `bifrost rollback <pkg>` | put the previous version back by hand |
| `bifrost key <hex>` | store the signing key |
| `rc asgard status` / `check` | Asgard's release, slot, hold flag / check GitHub now |

Logs: `/var/log/bifrost.log`, `/var/log/asgard.log`.

## Layout

```
manifest.lua            signed release (generated)
dist/bifrost-boot.lua   first-time installer (generated)
tools/                  release.py, packages.json (what installs where), release-state.json
Colossus/ Skala/ Vulcan/ Prometheus/ Icarus/   the programs
Asgard/ Bifrost/        the update system
Mimir/                  wiki and GitHub reader for the terminal
Huginn/                 component scout for the storage/factory work (not released)
Holo/                   base map and decorations for the hologram projector
Courier/                drone hauling: controller + drone firmware (drone.lua)
Muninn/                 ME deliveries to machines; muninn-test.lua is the original bench test (not released)
_tests/                 headless tests (desktop Lua 5.3); see _tests/README.md
```
