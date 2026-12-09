# LiveSync character fixtures

Synthetic answers of `GET /character/poe2/<name>` (`{ "character": { ... } }`), shaped after GGG's API reference and
after what `ImportTab` reads. No real response was captured; the item, gem, base and passive names are real PoB data
(tree `0_5`), so every file imports into a headless build with non-zero Life, ES and DPS
(see `TestLiveSyncCharModel_spec.lua`, "fixtures are importable").

The files are a cumulative timeline of one character, `LiveSyncWitch` (realm `poe2`, league `Standard`, class
`Infernalist`). Each step starts from the previous one.

| File | Level | Change from the previous step | Hash |
|---|---|---|---|
| `char_base.json` | 60 | the base character | A |
| `char_noise.json` | 60 | volatile data only (same build as base) | A |
| `char_levelup.json` | 61 | base + 1 level + 2 passives | B |
| `char_gear.json` | 61 | levelup + helmet swapped + Ring 1 gains a mod | C |
| `char_gems.json` | 61 | gear + support swap, gem level, new skill | D |

## char_base.json

- Character: id 64 hex chars, `experience` 95123456, `metadata.version` "0.5.0".
- Equipment (12 items, all rare unless noted; ItemMod objects `{ description, flags? }` unless noted):

| inventoryId (x) | PoB slot | Item | Notes |
|---|---|---|---|
| Weapon | Weapon 1 | Doom Song, Attuned Wand | quality 20, `grantedSkills` "Grants Skill: Level 11 Mana Drain" |
| Offhand | Weapon 2 | Rune Veil, Plumed Focus | quality 10 |
| Helm | Helmet | Doom Crown, Jade Tiara | quality 8; +62 ES, +48 Life, +35% Fire Res, +19 Int |
| BodyArmour | Body Armour | Storm Shroud, Mystic Raiment | quality 20; Desert Rune socketed, `runeMods` "+14% to Fire Resistance" |
| Gloves | Gloves | Grim Grasp, Pauascale Gloves | `corrupted`, `enchantMods` "8% increased Cast Speed" |
| Boots | Boots | Gale Stride, Flax Sandals | quality 5; item `fractured`, mod "30% increased Movement Speed" has `flags.fractured`; "+25 to maximum Energy Shield" is a plain string mod |
| Amulet | Amulet | Eagle Beads, Lapis Amulet | implicit "+12 to Intelligence"; "15% increased Fire Damage" has `flags.desecrated` |
| Ring | Ring 1 | Woe Loop, Sapphire Ring | implicit "+24% to Cold Resistance"; +60 Mana, +26% Fire Res, +12 Int |
| Ring2 | Ring 2 | Corpse Coil, Ruby Ring | implicit "+27% to Fire Resistance" |
| Belt | Belt | Brood Cord, Invoking Belt | implicit "10% increased Cast Speed" |
| Flask (0) | Flask 1 | Undiluted Gargantuan Life Flask of the Distiller (magic) | "Currently has 42 Charges" |
| Flask (1) | Flask 2 | Gargantuan Mana Flask (normal) | "Currently has 60 Charges" |

- Jewels: Storm Spark, Sapphire (`PassiveJewels`, x 14 = tree socket 61419; model slot `Jewel 14`, PoB slot `Jewel 61419`).
- Skills (gem Items, supports in `socketedItems`, supports have Level 1):
  - Fireball, Level 14, Quality 10%: Controlled Destruction, Fire Penetration I, Pierce I
  - Flame Wall, Level 12: Searing Flame I
  - Frostbolt, Level 11: Elemental Focus
- Passives: 49 `hashes` (a connected path from the Witch start 54447, including the jewel socket 61419 and the
  Infernalist nodes 63484, 18158, 64379, 24135), `specialisations` set1 = [21560], set2 = [3472], set3 = [] (51 nodes in all).
  `skill_overrides` picks attributes on 10 attribute nodes: Strength on 57710, Dexterity on 34058, Intelligence on
  22419, 18407, 47555, 39886, 56935, 8616, 46819, 4456. `jewel_data` = { "14": { type = "JewelInt" } }.
  `quest_stats`: "+10% to [Resistances|Cold Resistance]", "+30 to [Spirit|Spirit]", "+20 to maximum [Life|Life]",
  "+2 Weapon Set Passive Skill Points" (twice). No `mastery_effects` / `alternate_ascendancy` (PoE1 only).
- Normalized: 12 items + 1 jewel, 3 skills, 51 passives.
- Headless PoB (this commit): Life 1148, ES 1591, Mana 668, Spirit 30, CombinedDPS ~857.4 (FullDPS 0), Fire/Cold/Lightning/Chaos
  68/75/22/13.

## char_noise.json (same hash as base)

Only volatile differences from base: `experience` 96987654, `current: true`, `metadata.version` "0.5.1"; new item ids
(equipment, jewels, socketed rune, gems, supports); icon URLs get `?v=2`; Flask 1 "Currently has 17 Charges", Flask 2
"Currently has 3 Charges"; gem Experience `additionalProperties` +54321; equipment array shuffled, skills array reversed,
Fireball's supports reversed, passive `hashes` shuffled, `quest_stats` reversed; every JSON object's keys reordered.
`CharModel.Hash` must equal base's and `Diff.Compute(base, noise).empty` is true.

## char_levelup.json

- `level` 60 -> 61, `experience` 104567890.
- `hashes` + 58362 "Elemental Ailment Chance" (normal, next to the allocated 60230) and 51335 "Affliction Enforcer"
  (notable, next to 58362).
- Diff from base: `level = { from = 60, to = 61 }`, `passivesAdded = { {51335, "Affliction Enforcer"}, {58362, "Elemental Ailment Chance"} }`
  (sorted by id), nothing else. Headline "Lv 61 | +2 passives".
- Headless PoB: Life 1160, Mana 672, DPS unchanged.

## char_gear.json

- Helmet (inventoryId `Helm`) replaced: "Doom Crown, Jade Tiara" -> "Gale Crown, Desert Circlet" (quality 20; +102 ES,
  +80 Life, +30% Cold Res, +28% Lightning Res). Diff kind `swapped`.
- Ring 1 (inventoryId `Ring`, "Woe Loop, Sapphire Ring") gains the explicit mod "+15% to Chaos Resistance". Diff kind `modified`,
  `modsAdded = { "+15% to Chaos Resistance" }`, `modsRemoved = { }`.
- Diff from levelup: items Helmet (swapped), Ring 1 (modified); no level, passive or skill change.
  Headline "Lv 61 | Helmet swapped | Ring 1 modified".
- Headless PoB: Life 1192, ES 1719, Mana 634, Fire 33%, Lightning 50%, Chaos 28%, Int 99.

## char_gems.json

- Fireball: support Pierce I replaced by Fork, gem Level 14 -> 15 (quality stays 10%).
- New skill gem: Solar Orb, Level 10, supported by Rapid Casting I.
- Diff from gear: skills Fireball `changed` (`supportsAdded = { "Fork" }`, `supportsRemoved = { "Pierce I" }`, level 14 -> 15) and
  Solar Orb `added` (level 10, supports { "Rapid Casting I" }). Headline "Lv 61 | Fireball changed | +1 skill".
- Headless PoB: CombinedDPS ~977.3 (+14.0% on gear).

## Regenerating

The files were written by a one-off Python script (not kept); edit them by hand and keep this README and the specs in step.
