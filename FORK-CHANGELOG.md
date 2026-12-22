# Fork changelog

<!-- cspell:ignore PKCE Deathloom Orbhoarder orbhoarder Graphify graphifyignore -->

Changes in this fork compared with [Path of Building Community](https://github.com/PathOfBuildingCommunity/PathOfBuilding). Upstream's own changes are in `CHANGELOG.md` / `changelog.txt`. Those files are left as upstream has them.

**How to maintain:** every PR adds a line under **Unreleased**. Once the fork has its own releases (the `master` release branch), rename **Unreleased** to the release version and date, and start a new empty section.

## [Unreleased]

### Changed
- **The bundled copy's folder is Documents\Orbhoarder** (was Documents\Loot Goblin): settings, BuildSync.json and the default build save path (`Documents\Orbhoarder\Builds`) follow the app's name. While only the old folder holds PoB's settings it keeps being used, so nothing breaks before Orbhoarder moves it. `SyncServer.lua` uses the same rule; its GitHub user agent says Orbhoarder.
- Regenerated src/Data/ModCache.lua (the parsed-mod cache) for the current game data and parser. No mod parses worse; a few now parse.
- CI: the ModCache check now really runs. It loads the app with the module path it needs and fails if loading fails; before, it loaded nothing and always passed.
- README: the fork header now says Orbhoarder (not Loot Goblin), explains build sync with Discord and private sharing through Orbhoarder's local gateway, and links Orbhoarder's PRIVACY.md and SECURITY.md (docs only).
- **Build sync can talk to Orbhoarder's private sharing:** the sync may use plain http to `127.0.0.1` only, where Orbhoarder runs a local gateway that encrypts every build on the PC before it goes to the login service, so nobody else (not even whoever runs the service) can read it. Every other address stays https-only; the local one never follows redirects or goes through a proxy.
- CLAUDE.md: a short repo map (where the calculations, data, servers and tests live) so coding sessions find files without searching the whole repo

### Fixed
- **Ctrl+click on a link in a text field only opens web links:** it handed the whole text to the system's "open", so a shared build's notes could start a `file://` path or another protocol handler. Now only the `http(s)` link under the click (else the first one in the text) is opened. (#54)
- **Sign-in with the Path of Exile account uses secure random numbers:** the PKCE code verifier and state were made with `math.random` seeded by the clock, so they could be guessed. They now come from the system's secure random source (`BCryptGenRandom` on Windows, `/dev/urandom` elsewhere) and the sign-in fails rather than fall back to the weak generator. (#53)
- **Orbhoarder's Discord sign-in no longer shares PoB's GitHub sign-in:** `SyncServer.lua --session-target PathOfBuilding-Fork/<name>` keeps a sign-in made through `--test-base` (Orbhoarder's Discord login service) in its own Windows Credential Manager entry and skips the pasted token, so opening PoB never sends it to GitHub and signs the friend out. Without the option nothing changes. (#56)

### Added
- **`.graphifyignore`** so the Graphify code index skips the generated game data (`src/Data`, `src/TreeData`) and bundled `runtime/` libraries, keeping the graph under the free plan's 25,000-node limit. Not used by PoB itself; delete it to index everything. Tooling only.
- **CLAUDE.md** with the Orbhoarder rules for Claude sessions (git, GGG, art and data-source rules, plugin use, checks, pin flow). Docs only.
- **poe.ninja prices in the unique list** (Orbhoarder B4): when Orbhoarder has poe.ninja prices it writes `runtime/orbhoarder-unique-prices.txt` (its selected league, chaos); the Items tab unique list then shows the cheapest version's price after each name, a "Sort by poe.ninja price" entry, and a tooltip line with the cheapest to dearest price, league and age. Read at most once a minute; no file means the list looks as before. PoB itself never goes online for this.
- **`ImpactServer.lua` also runs inside the official Path of Building for PoE2** (Orbhoarder PoE2 wave P4): Orbhoarder copies this file and `runtime/PoBHeadless.exe` into its PoB-PoE2 download, so PoE2 gets build impact in price check, the build's gear, gems, tree map and levelling plan. Compatibility only: objects are built the PoE2 way when PoB-PoE2's `new()` takes arguments, item compares come from PoB-PoE2's item tooltip (anoints copied, runes not), `PathOfBuilding2` build files are accepted, tree links read from `connections`. PoE1 code paths are unchanged. New smoke job `smoke-poe2` runs the commands inside PoB-PoE2 v0.23.1 against `tools/smoke/poe2.xml`.
- **Capability list at start** (Orbhoarder S6): the `ready` line of `ImpactServer.lua` and `SyncServer.lua` now carries `fork`, `protocol` and `caps` (every command name, plus `equipped.file` and `timeless.find` for options added later), so Orbhoarder can hide or explain a feature this copy can't do instead of showing an error. Smoke test checks the list covers every command it sends.
- **Headless `equipped` from a character file** (`{"file": "<path>.xml"}`): takes the gear of the file's active item set (the file PoB's own Import character filled) into the hidden live loadout, so `impact` answers "vs character" again without Orbhoarder calling GGG's character pages. The build's tree, tree jewels and gems are used. Smoke test covers it.
- **Open a build on the Import tab for Orbhoarder** ("Update in PoB"): `--orbhoarder-import "<build>.xml"` at start, or, while PoB is running, a path written to `runtime/orbhoarder-open.txt` (checked once a second, then deleted, so no second PoB window). Unsaved changes get the usual save question first. Only the tab is opened: the player still starts the character import.
- **Timeless jewel seed search** (headless `timeless` with `find`): `find: "options"` lists every outcome each notable in a socket's radius can get with that jewel (legion passive name or added stat line) and how many seeds give it; `find: "search"` with `wants` (an outcome, on one notable or anywhere in radius with a minimum count) returns the best 100 seeds and what they hit. Reads the jewel LUTs directly for every seed (conqueror only changes the keystone), so the tree isn't rebuilt. Smoke test covers both.

### Changed
- **PoE2 smoke test moved out:** the `smoke-poe2` job (with `tools/smoke/smoke_poe2.py` and `poe2.xml`) is gone; it runs in [Deathloom/PathOfBuilding-PoE2](https://github.com/Deathloom/PathOfBuilding-PoE2) now, which Orbhoarder pins. Fork-edited files also carry `cspell:ignore` lines for the fork names so Spell Checker passes.
- **Upstream dev merged for league 3.30 (Covens):** 3.30 and 3.30 Ruthless passive trees, 3.30 uniques, Wickerman equipment, Wickerman Viscera mods, Polaric Devastation, 3.30 flask mods (Pathfinder, Regenerative Runes), regenerated trade data and 3.30 item paste fixes. Upstream has no 3.30 release yet, so this takes their dev branch up to 17f49335.

### Fixed
- **Levelling plan: finish a branch before starting another.** The order picked the nearest notable from anywhere on the tree each time, so it hopped between branches (Orbhoarder's next 5 could sit on opposite sides of the tree). A target that grows from near the last passive added now costs up to 1.5 steps less, so a branch is usually finished first.
- **Levelling plan: masteries only after a notable of their cluster.** A mastery was put right after the first passive of its group (or first in the list if a small passive of the group was already taken), so Loot Goblin's next-5 asked for a mastery the game wouldn't let you allocate yet. Now it waits for a notable of that group, as the game requires.

### Added
- **Headless `edit` command** (Loot Goblin window → edit loadouts): loads the build file fresh, applies edits the way PoB's own buttons do (rename / copy / delete a tree, item set or skill set; new loadout = copies of a tree, item set and skill set under one name; gem enabled / level / quality; skill group on/off; allocate / refund a passive with its path) and returns the build as PoB saves it. Smoke test covers it.

### Added
- **Build sync handles deletions.** Push deletes on GitHub the builds you deleted from your folder (only if nobody changed them there since your last sync). Pull moves builds their owner deleted on GitHub into `Deleted builds` next to your builds folder (only if you hadn't changed them; edited ones stay and are pushed again). Renames and moves sync as delete + new file. Safety: never on a truncated GitHub listing, and nothing is deleted when 20+ files and more than half of the folder would go at once (moved or emptied folder). Worker `delete` action (GitHub contents API with the last synced sha). 5 new specs.

### Added (CI)
- **Loot Goblin smoke test** (`tools/smoke/smoke.py`, workflow *Loot Goblin smoke test*): runs every headless command the overlay uses (load, info, impact, gear, loadouts, gems, tree, treeMap) against PoB's test builds on Windows, for each PR into dev, each push to dev, and each weekly upstream release branch. Catches upstream changes that break the overlay without a merge conflict.

### Added
- `plan` gems carry the build's gem level, the gem's normal max level and the character level that gem level needs ("hold Clarity at 5").
- `plan` returns the build's bandit choice (`bandit`: None = kill all, Oak, Kraityn, Alira) for the campaign guide.
- `plan` also returns `keptIds` and the next step's gems (`nextGems`, `nextSkillSet`) (nodes carried over from the previous levelling tree) for the tree map's levelling view.
- **Levelling planner for Loot Goblin** (headless `plan` command): takes the character level and quest passive points, picks the levelling tree whose name carries the next level ("Level 30", "lvl 30", "Lv. 30"; the selected loadout is the end goal) and returns the order to take its nodes from the previous tree (nearest notable / keystone / jewel socket first, small passives on the way, masteries after a node of their group), how many should be taken by now, nodes to refund, new ascendancy notables and the matching skill set's gems with their level requirements. Smoke test covers it with `tools/smoke/levelling.xml`.
- **Tree map for Loot Goblin** (headless `treeMap` command): the whole passive tree as PoB lays it out (node positions, groups, links, names, stats) per tree version, plus the nodes the selected loadout and the live character allocate (masteries with their effect). Layout is skipped when the overlay already has that tree version.

### Security
- **Build sync: safe file names only** (security review part 3): Pull now refuses repo paths that could leave the builds folder or misbehave on Windows (backslashes, `:`, `..`, device names like `CON`/`NUL`, trailing dots/spaces, control characters), anything other than `.xml`/`.txt`, paths deeper than 6 folders and files over 10 MB. The worker re-checks the file name and blob sha before writing. Requests are https-only (also after redirects, max 3), downloads are capped at 10 MB, and PoB's "skip SSL check" option is no longer applied to requests that carry the GitHub sign-in. Owner / repo / branch typed in Sync... are validated before they go into API URLs. The build-impact server refuses build files over 32 MB (friends' builds are other people's data).

### Added
- **Per-player builds repos** (opt-in): Sync... → *Per-player repos* = `builds-`. Push goes to your own private repo `<owner>/builds-<player>`; Pull reads every `builds-*` repo you've been given access to, and from each only that player's folder (a repo can't write into anyone else's folder). Empty = one shared repo, as before. SyncServer `configure` takes `repoPrefix`. Set-up for the POE-Builds org (access-request form, `/approve` workflow that grants read access, own repo created on join, migration workflow) in `tools/poe-builds-access/`.
- **Self-update for Loot Goblin's copy** (#19): with `src\bundled.cfg` and an installed-style `src\manifest.xml` (branch + platform, written by Loot Goblin's download) PoB's own updater runs against the fork's `master` branch. New workflow **Release PoB (master)** regenerates `manifest.xml` and sets `master` to the released branch plus that commit. `HeadlessWrapper.lua` is now in the manifest (ImpactServer needs it); SyncServer finds `manifest.xml` in `src` too.
- `SyncServer.lua` `report` command: Loot Goblin's problem reports become issues in the builds repo (label `auto-report`, one issue per problem, repeats as comments), sent with the user's own GitHub sign-in (#18).
- **Headless build sync for Loot Goblin** (`src\SyncServer.lua`): sign in with GitHub, Pull / Push / Sync now and player folder from the overlay, sharing PoB's sign-in and `BuildSync.json` (#17).
- Tree tab data for Loot Goblin (#11).
- **Bundled mode** for the copy shipped inside Loot Goblin (`src\bundled.cfg`): no PoB updater, settings in `Documents\Loot Goblin\PathOfBuilding`, builds in `Documents\Loot Goblin\Builds` (#14).
- Updater points at this fork (`manifest.xml`, `update_manifest.py`) (#1).
- **Push / Pull builds** to POE-Builds/poe-builds via the GitHub API. Conflicts are kept as "(GitHub copy)". The token is stored in Windows Credential Manager (#2, #3).
- **Headless impact server** for Loot Goblin: item impact on the build (#4); comparison with the live character's items, tree, gems and level (#5); build gear in game text format (#6); loadouts, loadout switching and gems (#7); gems by gear piece (#9, #10).
- **Sign in with GitHub** (device flow, POE-Builds GitHub App), **auto sync** (pull on start, push after save), **Sync now**, and a first-run "Share builds with your group?" prompt (#8).

### Fixed
- Build sync re-reads `BuildSync.json` before each Pull/Push, records the build save path in it, and no longer signs out when another app (Loot Goblin) already renewed the shared GitHub sign-in (#17).
- Pull no longer makes a "(GitHub copy)" of builds that were only edited locally (#8).
- Gems by gear piece: a card for every gear piece; body armour no longer matched to a swap-weapon group (#10).
