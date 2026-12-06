# Run Coach game reference (macOS)

The Run Coach uses definitions from a local catalog only when both the catalog
version and game commit match the installed game. The first supported archive
is Slay the Spire 2 beta **v0.114.0**, game commit **a7b9a9c0**.

With Python 3, run this from the repository root before using the coach:

```sh
python3 scripts/import-coach-catalog.py
```

The importer reads `release_info.json` from the Steam game app and downloads the
matching English files from the [pinned Spire Codex archive][archive]. For a
custom Steam library, pass `--game-app /path/to/SlayTheSpire2.app`. The coach
looks for the running game and otherwise checks Steam's default library.

The generated catalog stays out of the repository at
`~/Library/Application Support/AscensionCompanion/vault/coach-catalogs/v0.114.0.json`.
It records the archive commit and SHA-256 of every source file. It includes
717 card definitions across all six characters and other card pools, with
reported upgrade text or deltas, plus 315 relics, 67 potions, 71 events,
22 enchantments, eight Ancient pools, and related mechanics. Some effects
depend on the live game or have incomplete source text.

The coach sends matching definitions for owned cards, relics, and potions
and uses local text recognition on the captured screenshot to match visible
titles. It also matches names mentioned in typed questions. The game
screenshot still supplies the current options and costs. Unreadable text,
ambiguous titles, and effects that the game computes at runtime may require
opening the game tooltip or typing a choice. Catalog retrieval does not need
a second model call and the app does not download data during play.

When the game updates, the importer needs a verified archive for the new
version. Before adding one, cross-check the installed game version and
commit, archived entries, and game patch notes. If a matching catalog is
missing, the coach still reads the screenshot and owned items from the save.
It tells the model that the current definitions are unavailable. On schema 22
live saves the coach includes the owned deck and current act; it reports the
total floor as unknown when the save has no room history.

Spire Codex provides the extracted data as a [community reference][terms].
Game data belongs to Mega Crit Games. The importer downloads a local copy
for reference without bundling this game text in the repository.

To run the test against the generated reference as well as the small
test fixture:

```sh
cd TheVault
SPIREVAULT_TEST_CATALOG="$HOME/Library/Application Support/AscensionCompanion/vault/coach-catalogs/v0.114.0.json" swift test
```

[archive]: https://github.com/ptrlrd/spire-codex/tree/f0ae87c82be5ddc27230d5b2098d715f51cd3136/data-beta/v0.114.0
[terms]: https://github.com/ptrlrd/spire-codex/blob/main/API_TERMS.md
