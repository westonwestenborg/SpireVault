#!/usr/bin/env python3
"""Prepare a local-only Run Coach catalog from an exact archived game build."""

import argparse
from concurrent.futures import ThreadPoolExecutor
import hashlib
import json
from pathlib import Path
import re
import sys
from tempfile import NamedTemporaryFile
from urllib.request import urlopen

SOURCE = "https://github.com/ptrlrd/spire-codex"
RAW = "https://raw.githubusercontent.com/ptrlrd/spire-codex"
# Archive is checked against the installed game version and its game commit.
# Add a verified archive here when the game updates. Never use the moving beta URL.
ARCHIVES = {
    "v0.114.0": ("a7b9a9c0", "f0ae87c82be5ddc27230d5b2098d715f51cd3136"),
}
STEAM_GAME = Path.home() / (
    "Library/Application Support/Steam/steamapps/common/Slay the Spire 2/SlayTheSpire2.app"
)
CATALOG_DIR = Path.home() / "Library/Application Support/AscensionCompanion/vault/coach-catalogs"
FILES = {
    "card": "eng/cards.json",
    "relic": "eng/relics.json",
    "potion": "eng/potions.json",
    "event": "eng/events.json",
    "enchantment": "eng/enchantments.json",
    "character": "eng/characters.json",
    "mode": "eng/game_modes.json",
    "keyword": "eng/keywords.json",
    "mechanic": "eng/glossary.json",
    "affliction": "eng/afflictions.json",
    "ascension": "eng/ascensions.json",
    "monster": "eng/monsters.json",
    "power": "eng/powers.json",
    "ancient": "ancient_pools.json",
}
REQUIRED_COUNTS = {
    "v0.114.0": {"card": 717, "relic": 315, "potion": 67, "event": 71,
                  "enchantment": 22, "character": 6, "ancient": 8},
}


def plain(value):
    if not isinstance(value, str):
        return ""
    # Strip game's BBCode visual tags, without changing actual mechanics text.
    return " ".join(re.sub(r"\[/?(?:[a-z][a-z0-9_-]*)(?:=[^]]*)?\]", "", value).split())


def options(record):
    result = []
    for item in record.get("options") or []:
        if isinstance(item, dict):
            description = plain(item.get("description"))
            title = plain(item.get("title") or item.get("name"))
            if title and description:
                result.append(f"{title}: {description}")
    return " | ".join(dict.fromkeys(result))


def monster_facts(record):
    def stat_range(low, high):
        if low is None:
            return str(high) if high is not None else ""
        return f"{low}–{high}" if high not in (None, low) else str(low)

    facts = []
    hp = stat_range(record.get("min_hp"), record.get("max_hp"))
    hard_hp = stat_range(record.get("min_hp_ascension"), record.get("max_hp_ascension"))
    if hp:
        facts.append(f"{hp} HP" + (f" ({hard_hp} with Ascension scaling)" if hard_hp else ""))
    innate = [f"{p['power_id']} {p['amount']}" for p in (record.get("innate_powers") or [])
              if p.get("power_id") and p.get("amount") is not None]
    if innate:
        facts.append("Innate powers: " + ", ".join(innate))
    for move in record.get("moves") or []:
        name = plain(move.get("name"))
        if not name:
            continue
        details = [plain(move.get("intent"))]
        damage = move.get("damage") or {}
        if damage.get("normal") is not None:
            hit = f"{damage['normal']} damage"
            if damage.get("ascension") not in (None, damage["normal"]):
                hit += f" ({damage['ascension']} with Ascension scaling)"
            if damage.get("hit_count", 1) != 1:
                hit += f" × {damage['hit_count']}"
            details.append(hit)
        if move.get("block") is not None:
            details.append(f"{move['block']} Block")
        listed = ", ".join(filter(None, details))
        facts.append(f"{name}: {listed}" if listed else name)
    return " | ".join(facts)


def compact(kind, records):
    for item in records:
        entry = {"kind": kind, "id": item["id"], "name": plain(item["name"])}
        if not entry["name"]:
            raise ValueError(f"{kind} {entry['id']} has no English name")
        description = plain(item.get("description"))
        if kind == "card":
            cost = "X" if item.get("is_x_cost") else item.get("cost")
            traits = [item.get("rarity_key"), item.get("type_key")]
            if cost is not None:
                traits.append(f"{cost} energy" if isinstance(cost, str) or cost >= 0 else "unplayable")
            if item.get("is_x_star_cost") or item.get("star_cost"):
                traits.append(f"{'X' if item.get('is_x_star_cost') else item['star_cost']} Stars")
            keywords = item.get("keywords_key") or item.get("keywords") or []
            if keywords:
                traits.append(", ".join(keywords))
            description = f"[{', '.join(t for t in traits if t)}] {description}".strip()
            entry["character"] = item.get("color")
            entry["upgraded"] = plain(item.get("upgrade_description")) or None
            upgrade = item.get("upgrade")
            if upgrade:
                # Some upgrades change energy cost/keywords only. Codex omits
                # upgrade_description in these cases but exports the delta.
                entry["upgradeChanges"] = ", ".join(
                    f"{key.replace('_', ' ')}: {value}" for key, value in upgrade.items()
                )
        elif kind == "event":
            # Story prose isn't useful during a choice. Option conditions
            # and actual costs may vary and the visible screen takes priority.
            description = options(item)
        elif kind == "ancient":
            # Store eligibility, never imply this is what was offered.
            pool_names = [
                f"{pool['name']}: " + ", ".join(
                    relic["id"] + (f" ({relic['condition']})" if relic.get("condition") else "")
                    for relic in pool["relics"]
                )
                for pool in item.get("pools", [])
            ]
            entry["eligibility"] = " | ".join(pool_names)
        elif kind == "enchantment":
            extra = plain(item.get("extra_card_text"))
            if extra and extra != description:
                description = f"{description} Card effect: {extra}".strip()
        elif kind == "monster":
            description = monster_facts(item)
        elif kind == "mode" and item.get("max_ascension") is not None:
            description = f"{description} Maximum Ascension: {item['max_ascension']}."
        entry["description"] = description
        yield entry


def download(archive, version, filename):
    url = f"{RAW}/{archive}/data-beta/{version}/{filename}"
    with urlopen(url, timeout=30) as response:
        data = response.read()
    return json.loads(data), hashlib.sha256(data).hexdigest()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--game-app", type=Path, default=STEAM_GAME)
    parser.add_argument("--output-dir", type=Path, default=CATALOG_DIR)
    args = parser.parse_args()
    info = json.loads((args.game_app / "Contents/Resources/release_info.json").read_text())
    version = info["version"]
    if version not in ARCHIVES:
        raise ValueError(f"No verified Spire Codex archive pinned for {version}.")
    game_commit, archive = ARCHIVES[version]
    if info["commit"] != game_commit:
        raise ValueError(f"Installed {version} game commit {info['commit']} does not match the verified {game_commit}.")

    entries = []
    counts = {}
    inputs = {}
    with ThreadPoolExecutor(max_workers=6) as pool:
        files = {kind: pool.submit(download, archive, version, path) for kind, path in FILES.items()}
        for kind, future in files.items():
            records, digest = future.result()
            compacted = list(compact(kind, records))
            if len({item["id"] for item in compacted}) != len(compacted):
                raise ValueError(f"Non-unique {kind} IDs in pinned archive")
            counts[kind] = len(compacted)
            inputs[FILES[kind]] = digest
            entries.extend(compacted)
    for kind, count in REQUIRED_COUNTS[version].items():
        if counts[kind] != count:
            raise ValueError(f"Expected {count} {kind} entries, received {counts[kind]}")
    if {entry["id"] for entry in entries if entry["kind"] == "character"} != {
        "IRONCLAD", "SILENT", "DEFECT", "REGENT", "NECROBINDER", "FOOL"
    }:
        raise ValueError("Archive does not contain all six characters")

    payload = {
        "formatVersion": 1,
        "gameVersion": version,
        "gameCommit": game_commit,
        "sourceCommit": archive,
        "sourceURL": f"{SOURCE}/tree/{archive}/data-beta/{version}",
        "sourceFilesSHA256": inputs,
        "entries": entries,
    }
    args.output_dir.mkdir(parents=True, exist_ok=True)
    output = args.output_dir / f"{version}.json"
    with NamedTemporaryFile("w", dir=args.output_dir, encoding="utf-8", delete=False) as temp:
        json.dump(payload, temp, ensure_ascii=False, separators=(",", ":"))
        temp_path = Path(temp.name)
    temp_path.replace(output)
    print(f"{version} ({game_commit}) from Spire Codex {archive}:")
    print(", ".join(f"{count} {kind}" for kind, count in counts.items()))
    print(output)


if __name__ == "__main__":
    try:
        main()
    except (OSError, KeyError, TypeError, ValueError) as error:
        sys.exit(f"Could not prepare Run Coach catalog: {error}")
