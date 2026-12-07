# Run Coach character guidance

The macOS Run Coach adds up to three decision cues for the current character when
the installed game and local catalog match Slay the Spire 2 beta **v0.114.0**,
game commit **a7b9a9c0**. The cues help evaluate the current deck, hand, and next
threat. Each cue asks about a tradeoff such as spending energy on setup or
preventing damage this turn.

The coach sends these notes with the stable portion of the run context. It uses
the current save and screenshot to assess the decision and names individual
cards as examples when it can verify that they are owned or offered. The shared
decision rules cover future builds, unknown characters, and runs without a
matching catalog.

The mechanics were checked against the locally generated [game catalog] from
Spire Codex archive commit `f0ae87c82be5ddc27230d5b2098d715f51cd3136`.
The questions are coaching heuristics. Their value depends on the current deck
and fight.

| Character | Checks in the catalog |
| --- | --- |
| Ironclad | `STRENGTH` and `VULNERABLE` affect attack damage. The `EXHAUST` keyword lasts for one combat. The `BURNING_BLOOD` relic heals at the end of combat. |
| Silent | `SLY` needs discard before turn end. The `POISON` power makes the target lose HP at the start of its turn. The `SHIV` token costs zero energy and Exhausts. |
| Regent | `VENERATE` gains Stars and `FALLING_STAR` spends them. The `FORGE` mechanic creates and strengthens `SOVEREIGN_BLADE`. Its energy cost and `RETAIN` keyword affect when to play it. |
| Necrobinder | The `SUMMON` mechanic brings in Osty or increases his max HP for the combat. The `DOOM` power checks remaining HP at the end of the enemy's turn. The `SOUL` token draws cards. |
| Defect | `CHANNELING` and `EVOKE` describe what happens when Orb slots are full. The `FOCUS` power changes Orb effectiveness. |
| Fool | `CHO_MELODY`, `KI_MELODY`, and `WAH_MELODY` check matching plays that turn. The `ARROW` mechanic and `IMPALED` power describe shooting and Dislodging arrows. `MOURNING_BLOW` creates `SADNESS`, `OPTIMISM` Exhausts it, and `PUNCH_OF_JOY` can turn it into `JOY`. |

Before adding a game build, verify its release metadata and recheck every cue
against its matching catalog. Then update the exact version and commit check and
run the archive test from `TheVault`:

```sh
SPIREVAULT_TEST_CATALOG="$HOME/Library/Application Support/AscensionCompanion/vault/coach-catalogs/v0.114.0.json" swift test --filter CoachCharacterGuidanceTests
```

[game catalog]: coach-game-catalog.md
