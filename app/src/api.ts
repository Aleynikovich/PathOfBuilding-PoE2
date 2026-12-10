// What the window asks of the Rust side (app/src-tauri/src/main.rs), and the shapes that come back.
// The tree shapes are the engine's own: src/Ext/Engine/Tree.lua.

import { convertFileSrc, invoke } from "@tauri-apps/api/core";
import { listen } from "@tauri-apps/api/event";

export interface EngineStatus {
  state: "starting" | "ready" | "failed";
  /** The engines running now: one until node power or gem power starts the others, and again after they stop. */
  engines: number;
  /** The engines that run for node power and gem power. */
  capacity: number;
  /** The other engines are starting because node power or gem power asked for them. */
  growing: boolean;
  pinned: boolean;
  bootMs: number;
  error: string | null;
  pobRoot: string | null;
  pobVersion: string | null;
}

export interface BuildEntry {
  name: string;
  path: string;
  folder: string;
  source: "pob" | "dev" | "sample";
  className: string | null;
  ascendancy: string | null;
  level: number | null;
  modified: number;
}

export interface BuildList {
  builds: BuildEntry[];
  folders: string[];
}

export type NodeType = "Normal" | "Notable" | "Keystone" | "Socket" | "ClassStart" | "AscendClassStart" | "Mastery";

export interface TreeNode {
  id: number;
  x: number;
  y: number;
  type: NodeType;
  name: string;
  stats: string[];
  ascendancy?: string;
  attribute?: boolean;
  /** The images PoB draws the node with. Sizes are half widths and half heights in tree units. */
  icon?: string;
  iconSize?: [number, number];
  /** Allocated, on the path being hovered, unallocated. A jewel socket is only its frame. */
  frame?: [string, string, string];
  frameSize?: [number, number];
  /** The pattern behind notables and keystones, faint until the node is allocated. */
  effect?: string;
  effectSize?: [number, number];
  /** The radius within which the pointer is on the node, in tree units. */
  size?: number;
}

/** x1, y1 ... x4, y4 in tree units. */
export type Quad = number[];

/** The artwork around the nodes, as PassiveTreeView:Draw uses it (src/Ext/Engine/Tree.lua). */
export interface TreeArt {
  /** Files in PoB's TreeData/<version>/. */
  files: string[];
  /** name -> [file (counted from 1), layer (counted from 1; 0 for a plain image), u0?, v0?, u1?, v1?] */
  images: Record<string, number[]>;
  groups: [x: number, y: number, image: string, halfWidth: number, halfHeight: number, isHalf: boolean][];
  decor: [x: number, y: number, image: string, halfWidth: number, halfHeight: number, nodeId: number][];
  /** Images and quads per state: normal, on the hovered path, allocated. One quad when all three are the same. */
  connectors: [a: number, b: number, ascendancy: string | false, images: (string | false)[], quads: Quad | Quad[], texture: number[]][];
}

export type Backdrop = [image: string, x: number, y: number, halfWidth: number, halfHeight: number, angle: number, brightness: number];

/** [a, b] is a straight line; [a, b, cx, cy, r] the shorter arc between them around (cx, cy). */
export type TreeLink = [number, number] | [number, number, number, number, number];

export type Attribute = "Str" | "Dex" | "Int";

export interface TreeState {
  alloc: number[];
  /** [id, points needed, next node towards the allocated tree (absent when the node touches it)] */
  reach: ([number, number] | [number, number, number])[];
  locked: number[];
  /** For allocated nodes that others hang from: [id, the nodes that go with it...] */
  depends: number[][];
  /** The jewel shown in an allocated socket. */
  jewels: [id: number, image: string][];
  /** The large images behind the tree, in drawing order. */
  backdrop: Backdrop[];
  /** Ascendancies not drawn: those PoB leaves out because another stands in their place, and once the build has
   *  an ascendancy, every other one, as in the game. */
  hiddenAscendancies: string[];
  /** The ascendancies whose nodes the engine moved into the circle in the middle of the tree: the build's own, and
   *  the one whose nodes it uses (Abyssal Lich uses Lich's, which keep the name "Lich"). Empty without an
   *  ascendancy. Node positions depend on it, so the tree must be asked for again if the ascendancy changes. */
  ownAscendancies: string[];
  points: { used: number; max: number; ascendancyUsed: number; ascendancyMax: number };
  className: string;
  ascendancy?: string;
  ascendancyName?: string;
  secondaryAscendancy?: string;
  attribute: Attribute;
  canUndo: boolean;
  canRedo: boolean;
}

export interface TreeData {
  version: string;
  nodes: TreeNode[];
  links: TreeLink[];
  art: TreeArt;
  classStart?: number;
  state: TreeState;
}

export interface Summary {
  name: string;
  className: string;
  ascendancy: string;
  level: number;
  allocatedNodes: number;
  /** PoB's output for the main skill, by its own names ("Life", "CombinedDPS", ...), and `MinionCombinedDPS`: the
   *  minion's CombinedDPS when the main skill is a minion skill (the player's own is 0 for it), absent otherwise. */
  stats: Record<string, number | undefined>;
  /** PoB's sidebar, top to bottom: [label, value] with PoB's colour codes, false for a gap. */
  sidebar: ([label: string, value: string] | false)[];
  /** What PoB warns about under its sidebar. */
  warnings: string[];
}

export interface Gem {
  name: string;
  level?: number;
  quality?: number;
  enabled: boolean;
  /** A PoB colour code, such as "^x7070FF". */
  color?: string;
  support: boolean;
  /** Where the gem is in its group, counted from 1. A gem is addressed by its group's index and this. */
  slot: number;
  /** PoB's key in its gem data, such as "Metadata/Items/Gems/SkillGemFireball". Absent for a skill an item or the tree grants. */
  id?: string;
  /** The gem's id in the game's BaseItemTypes table, which its art is found by. Not always `id`. */
  gameId?: string;
  /** The id of the skill the gem grants, such as "FireballPlayer". */
  skillId?: string;
  /** The skill's icon in the game files, such as "Art/2DArt/SkillIcons/SorceressGreaterFireball.dds". Supports have none. */
  icon?: string;
  /** The attribute the gem belongs to, which colours it: red, green, blue. Absent for a gem of none of them (white). */
  attr?: "Str" | "Dex" | "Int";
  tier?: number;
  /** The highest level the gem reaches without corruption. */
  maxLevel?: number;
  /** How many of it PoB counts, for minions and the like; 1 for most gems. */
  count: number;
  /** Present when PoB records it for the gem. */
  corrupted?: boolean;
  /** PoB's tooltip for the gem, as its Skills tab shows it, in the shape of `ItemSlot.lines`. Absent when PoB has no
   *  gem data for it. */
  lines?: ([text: string, size: number] | false)[];
}

export interface SkillGroup {
  index: number;
  label: string;
  slot?: string;
  enabled: boolean;
  /** The group the sidebar's numbers and node power are for. */
  main: boolean;
  /** What grants the skill, as PoB writes it: "Item:<item id>:<item name>", "Tree:<node id>", "Default Attack" (a
   *  weapon's own attack), "Explode" or "Thorns". Absent for gems the build put in itself. */
  source?: string;
  /** The weapon sets the group's skills can be used in: [1, 2], [1] or [2]. */
  weaponSets: (1 | 2)[];
  /** The group counts towards Full DPS: it is ticked for it and enabled. */
  fullDPS: boolean;
  /** What the group's Label box holds: "" when PoB names the group after its skill (`label`). */
  ownLabel: string;
  /** Its "Include in Full DPS" box, ticked or not (`fullDPS` also needs the group enabled). */
  inFullDPS: boolean;
  /** Why PoB doesn't let its Set 1 and Set 2 boxes change; absent when it does. */
  setsFixed?: string;
  gems: Gem[];
}

export interface ItemSlot {
  slot: string;
  label: string;
  /** The passive node a jewel sits in. */
  socket?: number;
  /** PoB's calculation uses the item now. False for the weapon set not in use, a jewel socket that isn't
   *  allocated or that the item doesn't have, Ring 3 without the slot, an item another one disables, a flask or
   *  charm that isn't switched on (`on`), and a charm beyond `Sheet.inventory.charmSlots`. */
  active: boolean;
  /** A flask's or charm's "Activate" box. Absent for other slots. */
  on?: boolean;
  /** 1 or 2 for the weapon slots, their swap slots ("Weapon 1 Swap") and the jewel sockets of both. */
  weaponSet?: 1 | 2;
  /** For a jewel socket on an item ("Weapon 1 Jewel Socket 1"): the item's slot. */
  parent?: string;
  name: string;
  title?: string;
  base?: string;
  /** The base's id in the game's BaseItemTypes table, such as "Metadata/Items/Weapons/OneHandWeapons/Wands/FourWand3":
   *  what its art and size in the inventory are found by. */
  baseId?: string;
  type?: string;
  rarity?: string;
  quality?: number;
  corrupted: boolean;
  /** How many rune sockets the item has. */
  sockets: number;
  /** What is in them, in socket order: a rune's (or soul core's) name, false for an empty socket. As long as `sockets`. */
  runes: (string | false)[];
  /** PoB's own tooltip: [text with colour codes, font size] per line, false for a separator. */
  lines: ([text: string, size: number] | false)[];
}

/** What the inventory looks like for the build. */
export interface Inventory {
  /** The weapon set PoB's calculation uses: the main skill's, or the Items tab's I/II when the skill works in both. */
  weaponSet: 1 | 2;
  /** How many charms PoB applies, 0 to 3: what the belt (and anything else) gives. Ticked charms beyond it do nothing. */
  charmSlots: number;
  /** PoB shows the third ring slot: something grants it. */
  ring3: boolean;
  /** The weapon set the Items tab's I/II switch shows. */
  shownSet: 1 | 2;
}

/** One choice of a list in PoB's Gem Options box. */
export interface Choice {
  value: string;
  label: string;
}

/** PoB's Gem Options box on its Skills tab: settings of the build, saved with it (src/Ext/Engine/Groups.lua). */
export interface GemOptions {
  /** "Sort gems by DPS", and the stat it sorts by: one of `stats`. */
  sortByDPS: boolean;
  sortStat: string;
  /** The level a gem goes in at: one of `levels` ("normalMaximum", "characterLevel"...). */
  defaultLevel: string;
  defaultQuality: number;
  /** Which supports the gem lists offer: one of `supports` ("ALL", "NORMAL", "LINEAGE"). */
  showSupports: string;
  showLegacy: boolean;
  stats: Choice[];
  levels: Choice[];
  supports: Choice[];
}

/** One slot of PoB's Items tab, shown or not, as its list of slots has it (src/Ext/Engine/Slots.lua). */
export interface SlotRow {
  slot: string;
  label: string;
  /** PoB's Items tab shows the slot now: the weapon set shown, the third ring slot only with the slot, a socket in
   *  the tree only when it is allocated. */
  shown: boolean;
  /** The id of the item in it, 0 for none. */
  item: number;
  /** The ids of the items its dropdown offers besides "None", in the dropdown's order (`Sheet.stock`). */
  choices: number[];
  /** A flask's or charm's "Activate" box; absent for other slots. */
  on?: boolean;
  weaponSet?: 1 | 2;
  /** For a jewel socket on an item: the item's slot. */
  parent?: string;
  /** For a jewel socket in the passive tree: its node. */
  socket?: number;
}

/** One item of the build, equipped or not. */
export interface StockItem {
  id: number;
  name: string;
  /** "NORMAL", "MAGIC", "RARE", "UNIQUE" or "RELIC". */
  rarity: string;
  type?: string;
}

/** An item as `ItemSlot` describes an equipped one, for any item of the build in any slot: its tooltip then says
 *  what putting it there would give. */
export type ItemShown = Omit<ItemSlot, "active" | "on" | "weaponSet" | "parent">;

/** A change to a skill group's own boxes; a field left out stays as it is. */
export interface GroupChange {
  label?: string;
  set1?: boolean;
  set2?: boolean;
  enabled?: boolean;
  fullDPS?: boolean;
}

/** A change to the Gem Options box; a field left out stays as it is. */
export type GemOptionsChange = Partial<Pick<GemOptions, "sortByDPS" | "sortStat" | "defaultLevel" | "defaultQuality" | "showSupports" | "showLegacy">>;

/** The parts of a build beside the tree (src/Ext/Engine/Sheet.lua). */
export interface Sheet {
  skills: SkillGroup[];
  items: ItemSlot[];
  inventory: Inventory;
  config: ConfigSection[];
  calcs: CalcSection[];
  /** PoB's Items tab, slot by slot, and every item of the build: for the list view. */
  slots: SlotRow[];
  stock: StockItem[];
  gemOptions: GemOptions;
}

/** One row of a section of PoB's Calcs tab. A row without a label holds the headings of the section's columns. */
export interface CalcRow {
  label?: string;
  /** One of PoB's colour codes, for the label. */
  colour?: string;
  /** The text of each cell, with PoB's colour codes left in; "" for an empty cell. */
  cells: string[];
}

/** A section of PoB's Calcs tab, as it shows it for the main skill. */
export interface CalcSection {
  name: string;
  /** The section's headline figure, shown beside its name. */
  extra?: string;
  /** PoB's colour code for the section: offence, life, mana, defence and so on. */
  colour: string;
  /** PoB starts with this section closed. */
  collapsed: boolean;
  rows: CalcRow[];
}

/** One option of PoB's Configuration tab, with PoB's colour codes left in its label. */
export interface ConfigOption {
  var: string;
  kind: "check" | "number" | "list";
  label: string;
  tip?: string;
  /** Set to something other than PoB's default. */
  changed: boolean;
  /** check: ticked or not. number: what was typed; absent when the field is empty and PoB uses `placeholder`. */
  value?: boolean | number;
  placeholder?: number;
  /** list: the labels of the choices, and the 1-based index of the one in use. */
  choices?: string[];
  selected?: number;
}

/** A section of the Configuration tab with the options that apply to the build as it is now. */
export interface ConfigSection {
  name: string;
  options: ConfigOption[];
}

export interface PowerStat {
  stat: string;
  label: string;
}

export interface Opened {
  name: string;
  path: string | null;
  summary: Summary;
  tree: TreeData;
  powerStats: PowerStat[];
  sheet: Sheet;
  loadMs: number;
}

export interface Edited {
  summary: Summary;
  state: TreeState;
  sheet: Sheet;
  ms: number;
}

export interface PowerRow {
  id: number;
  /** Passive points needed to reach the node. */
  distance?: number;
  /** One stat: its change from this node alone. */
  singleStat?: number;
  /** One stat: its change from the whole path to the node. */
  pathPower?: number;
  /** Combined view: DPS gained, as a fraction of current DPS. */
  offence?: number;
  /** Combined view: PoB's defence score. */
  defence?: number;
}

export interface Power {
  ticket: number;
  stat: string | null;
  maxDepth: number | null;
  nodes: PowerRow[];
  powerMax: { singleStat: number; offence: number; offencePerPoint: number; defence: number; defencePerPoint: number };
  ms: number;
  engines: number;
}

/** Spirit gems are the active gems cut from Uncut Spirit Gems, and persistent buffs from elsewhere. */
export type GemKind = "active" | "spirit" | "support";

/** One gem PoB knows (src/Ext/Engine/Gems.lua). */
export interface GemInfo {
  /** The gem's key in PoB's data: what the other gem requests take. */
  id: string;
  /** The game's own id, which differs from `id` for most gems. */
  gameId: string;
  skillId: string;
  name: string;
  kind: GemKind;
  tier?: number;
  /** PoB's tag names, sorted: "fire", "projectile", "spell"... */
  tags: string[];
  /** The tags as the game writes them under the gem's name. */
  tagString?: string;
  gemType?: string;
  family?: string;
  lineage: boolean;
  /** The weapons the gem needs, as the game lists them. */
  weapon?: string;
  /** The gem's colour as an attribute; absent for white gems. */
  attr?: Attribute;
  reqStr?: number;
  reqDex?: number;
  reqInt?: number;
  /** The character level the gem's first level needs. */
  levelReq?: number;
  maxLevel?: number;
  /** PoB's name for the skill's icon; supports have none. */
  icon?: string;
  /** Not a gem but a skill an item or the passive tree gives. PoB's gem list doesn't offer these. */
  granted?: "item" | "tree";
  legacy?: true;
}

export interface GemCatalog {
  gems: GemInfo[];
  /** The stats gems can be ranked by: the Skills tab's "Sort gems by DPS" list. */
  stats: PowerStat[];
  /** The build's own choice among them. */
  stat: string;
}

/** One socket of a skill group, as the gem requests address it. */
export interface GemSocket {
  /** The group, counted from 1 (SkillGroup.index), or "new" for the first gem of a new group. */
  group: number | "new";
  /** The socket, counted from 1 (Gem.slot); one past the group's last gem is a new socket. 1 for group "new". */
  slot: number;
}

/** The level every gem of a ranking is worked out at: "current" is the level of the gem in the socket. */
export type GemLevel = "max" | "character" | "current" | number;

/**
 * What a ranking measures: "main" is the build's main skill, as PoB's gem list does, so most supports change
 * nothing in a group that isn't the main skill; "group" is the socket's own group, as if it were the main skill.
 */
export type GemMeasure = "main" | "group";

/** How to rank the gems for one socket; a field left out is left to the socket and the build. */
export interface GemRankOptions {
  /** A socket holding a gem ranks gems of its kind; a new socket ranks supports unless told "active". Leave it out
   *  for group "new": a new group always ranks active gems, and the engine refuses "active" or "support" there. */
  kind?: "active" | "support" | null;
  /** One of GemCatalog.stats; the build's own choice when left out. */
  stat?: string | null;
  /** The build's default gem level setting when left out. */
  level?: GemLevel | null;
  /** "main" when left out. */
  measure?: GemMeasure | null;
}

export interface GemRow {
  id: string;
  /** The stat with this gem in the socket; absent when PoB's number isn't finite. */
  value?: number;
  /** false when the gem can't work there; `reason` then says why. */
  usable: boolean;
  reason?: string;
}

/** The gems that could go into one socket, ranked as PoB's gem list does. */
export interface GemPower {
  ticket: number;
  /** "new" is the first gem of a new skill group. */
  kind: "active" | "support" | "new";
  group: number | "new";
  slot: number;
  /** The id of the gem in the socket now. */
  current?: string;
  stat: string;
  measure: GemMeasure;
  /** The stat as the build is now: of the main skill, or of the group's own with measure "group". */
  base?: number;
  /** Supports that can support a skill of the group; empty for active sockets. */
  canSupport: string[];
  /** Usable gems by value, best first, then the others. */
  rows: GemRow[];
  ms: number;
  engines: number;
}

/** What allocating a node (or deallocating an allocated one) would change, as PoB's tree tooltip says it. */
export interface NodePreview {
  /** "deallocate" for an allocated node, "granted" for a node an item grants (previewed as removed). */
  mode: "allocate" | "deallocate" | "granted";
  /** This node alone: PoB's lines with its colour codes, without its heading. Empty when nothing would change. */
  node: string[];
  /** With the whole path to it, or everything that depends on it. Empty when that is the node alone. */
  path: string[];
  /** Nodes in that path, the node included; 0 when it can't be reached. */
  pathLength: number;
  /** PoB's heading sentence for each block. */
  headers: { node: string; path?: string };
}

export type EditOp = "alloc" | "dealloc" | "undo" | "redo";

/**
 * The game's own pictures, read from the player's Path of Exile 2 install while the app runs (app/gameart,
 * src-tauri/src/gameart.rs). Nothing of the game is in the repository. `artUrl(art, path)` gives a picture's address.
 *
 * Finding the picture of:
 * - an item base: `art.bases[item.baseId]` is `[w, h, path]`, w x h its size in inventory cells (ItemSlot.baseId);
 * - a unique: `art.uniques[item.title]?.[0]` (a few uniques have several pictures, one per variant; the first is
 *   the usual one); its size is its base's;
 * - a socketed rune or soul core: its name -> `art.runes[name]`, a base id -> `art.bases[baseId]`;
 * - a support gem, or an active gem as an item: `art.bases[gem.gameId]`, 1 x 1;
 * - a skill icon: `gem.icon` is a path already ("Art/2DArt/SkillIcons/SorceressGreaterFireball.dds"): `artUrl(art, gem.icon)`.
 *
 * Pictures are PNG at the game's own size: 108 px for one cell and 104 more for each further cell (1x1 108x108,
 * 2x1 212x108, 2x2 212x212, 1x3 108x316, 2x3 212x316, 2x4 212x420; a few are smaller), skill icons 64x64. A flask
 * is stored as three layers and comes as one picture of the full flask, 105x212. Fit a picture into its cells
 * (object-fit: contain). A picture the game hasn't got answers 404, so an <img> fires `error`: show the text instead.
 *
 * Addresses hold `key`, and stop working when the game is patched while the app runs. So when a picture fails, call
 * `api.gameArt()` again (it answers at once while nothing changed): if `key` changed, make every address again from
 * the new answer; if not, the game really hasn't that picture.
 */
export interface GameArt {
  /** Pictures can be loaded: `key` is set. */
  available: boolean;
  /** Why there are no pictures ("Path of Exile 2 wasn't found; set POE2_PATH to its folder"), or why the maps
   *  below are empty although pictures load (skill icons need no map). */
  reason?: string;
  /** The version of the game the addresses are for; it changes when the game is patched. */
  key?: string;
  /** Item base id -> [width in cells, height in cells, art path]. */
  bases: Record<string, [w: number, h: number, path: string]>;
  /** Unique name -> its art paths. */
  uniques: Record<string, string[]>;
  /** Rune or soul core name -> its base id in `bases`. */
  runes: Record<string, string>;
  /** The tabs of the game's Gemcutting window, in the window's order; empty without the maps. */
  tabs: GemTab[];
  /** A gem's `gameId` -> the tabs it is on, as indexes into `tabs`; a gem on no tab is left out. */
  gemTabs: Record<string, number[]>;
  /** A support gem's `gameId` -> the round icon it has in a support socket, an art path for `artUrl`. */
  supports: Record<string, string>;
}

/** One tab of the game's Gemcutting window ("Elemental", "Mace"...). Its pictures are interface pictures, named as
 *  the game's data names them: `artUrl(art, uiArtPath(tab.icon))`. A picture the game's data names wrongly is "":
 *  show the tab without it. */
export interface GemTab {
  id: string;
  name: string;
  icon: string;
  background: string;
}

/** The art path of one of the game's interface pictures, from the name the game's data gives it:
 *  "Art/2DArt/UIImages/InGame/Common/Separator" is the file "Art/Textures/Interface/2D/2DArt/UIImages/InGame/Common/Separator.dds". */
export function uiArtPath(name: string): string {
  const bare = name.replace(/\.dds$/i, "");
  return `Art/Textures/Interface/2D/${bare.replace(/^Art\//i, "")}.dds`;
}

/** The address of one of the game's pictures, for an <img> or a CSS url(), in any window of the app; null when the
 *  game's pictures can't be loaded. `path` is the game's own, in any case: "Art/2DItems/Rings/Basetypes/AmethystRing.dds".
 *  The game's fonts have addresses too, for an @font-face: "Art/2DArt/Fonts/fontin-smallcaps.ttf". */
export function artUrl(art: GameArt, path: string): string | null {
  return art.available && art.key ? convertFileSrc(`${art.key}/${path}`, "gameart") : null;
}

export const api = {
  status: () => invoke<EngineStatus>("status"),
  onStatus: (handler: (status: EngineStatus) => void) => listen<EngineStatus>("engine-status", (event) => handler(event.payload)),
  listBuilds: () => invoke<BuildList>("list_builds"),
  openBuild: (path: string) => invoke<Opened>("open_build", { path }),
  importCode: (code: string) => invoke<Opened>("import_code", { code }),
  reloadBuild: () => invoke<Edited>("reload_build"),
  /** Writes the open build with its edits to a file; answers with the path written. */
  saveBuild: (path: string) => invoke<string>("save_build", { path }),
  editTree: (op: EditOp, id?: number, attribute?: Attribute) => invoke<Edited>("edit_tree", { op, id: id ?? null, attribute: attribute ?? null }),
  /** What allocating (or deallocating) a node would change; changes nothing. */
  previewNode: (id: number) => invoke<NodePreview>("preview_node", { id }),
  /** Null when a newer request overtook this one while it waited for the engines. */
  nodePower: (stat: string | null, maxDepth: number | null, ticket: number) => invoke<Power | null>("node_power", { stat, maxDepth, ticket }),
  setMainSkill: (index: number) => invoke<Edited>("set_main_skill", { index }),
  /** `value`: true or false for a check, a number or "" (empty) for a number, the 1-based choice for a list. */
  setConfig: (name: string, value: boolean | number | "") => invoke<Edited>("set_config", { var: name, value }),
  gemCatalog: () => invoke<GemCatalog>("gem_catalog"),
  /**
   * Ranks the gems for one socket: `group` counts from 1 or is "new", `slot` counts from 1 and one past the
   * group's last gem is a new socket. Null when a newer ranking overtook this one while it waited for the engines.
   */
  gemPower: (group: number | "new", slot: number, options: GemRankOptions, ticket: number) =>
    invoke<GemPower | null>("gem_power", { group, slot, options, ticket }),
  /**
   * Puts a gem into a socket as PoB's gem box does; group "new" makes a new skill group for it. With the `level`
   * of the ranking it came from, it goes in at the level it was worked out at. Undo takes it back.
   */
  setGem: (group: number | "new", slot: number | null, gemId: string, level: GemLevel | null = null) =>
    invoke<Edited>("set_gem", { group, slot, gemId, level }),
  /**
   * PoB's tooltip for a gem that isn't in a socket, as its gem list shows it: the shape of `Gem.lines`. `level` is
   * the one a ranking was made at, with the socket's own level as a number where that was "current"; null is the
   * build's own setting. It rejects when the engine has no tooltip for the gem: show the gem without one then.
   */
  gemTooltip: (gemId: string, level: Exclude<GemLevel, "current"> | null = null) => invoke<{ lines: ([text: string, size: number] | false)[] }>("gem_tooltip", { gemId, level }),
  /** Changes a gem's level (1 to 99), quality (0 to 99) or whether it is enabled; null leaves that as it is. */
  editGem: (group: number, slot: number, change: { level?: number; quality?: number; enabled?: boolean }) =>
    invoke<Edited>("edit_gem", { group, slot, level: change.level ?? null, quality: change.quality ?? null, enabled: change.enabled ?? null }),
  /** Takes a gem out of its group; the gems after it move up. */
  removeGem: (group: number, slot: number) => invoke<Edited>("remove_gem", { group, slot }),
  // The list view's edits, made through PoB's own controls on its Skills and Items tabs; undo takes them back, except
  // the Gem Options, which PoB doesn't undo either
  editGroup: (group: number, change: GroupChange) => invoke<Edited>("list_edit", { cmd: "skills.group", args: { group, ...change } }),
  /** A new empty skill group at the end, as PoB's "New" button. */
  newGroup: () => invoke<Edited>("list_edit", { cmd: "skills.newGroup", args: {} }),
  /** Rejects for a group an item or the tree grants. */
  deleteGroup: (group: number) => invoke<Edited>("list_edit", { cmd: "skills.deleteGroup", args: { group } }),
  deleteAllGroups: () => invoke<Edited>("list_edit", { cmd: "skills.deleteAll", args: {} }),
  setGemOptions: (change: GemOptionsChange) => invoke<Edited>("list_edit", { cmd: "skills.options", args: change }),
  /** An item of the build into a slot; 0 empties it. */
  equipItem: (slot: string, item: number) => invoke<Edited>("list_edit", { cmd: "items.equip", args: { slot, item } }),
  /** A flask's or charm's Activate box. */
  activateItem: (slot: string, on: boolean) => invoke<Edited>("list_edit", { cmd: "items.activate", args: { slot, on } }),
  /** The Items tab's weapon set switch, I or II. */
  setWeaponSet: (set: 1 | 2) => invoke<Edited>("list_edit", { cmd: "items.weaponSet", args: { set } }),
  /** PoB's tooltip for a gem under the pointer in a gem box's list: the gem as it would go into the socket, then
   *  "Selecting this gem will give you:" when anything changes. Changes nothing. */
  gemCompare: (group: number, slot: number, gemId: string) =>
    invoke<{ lines: ([text: string, size: number] | false)[] }>("list_ask", { cmd: "gems.compare", args: { group, slot, gemId } }),
  /** An item of the build as it would be in a slot, its tooltip ending in "Equipping this item in <slot> will give
   *  you:". Changes nothing. */
  itemTooltip: (item: number, slot: string) => invoke<ItemShown>("list_ask", { cmd: "items.tooltip", args: { item, slot } }),
  /** One file of the tree's artwork: a DDS texture, already decompressed, or a PNG. */
  treeArt: (version: string, file: string) => invoke<ArrayBuffer>("tree_art", { version, file }),
  /** The game's pictures of items and gems (see GameArt). The first call after a patch or a PoB update takes a second
   *  or two; it rejects with "the engines are still starting" until they are, unless it was answered before. */
  gameArt: () => invoke<GameArt>("game_art"),
  /** Closes the window of a pane that was popped out; `id` is the one in the address the window was opened with. */
  closePopout: (id: string) => invoke<void>("close_popout", { id }),
};

/** Rust sends errors as plain text. */
export function errorText(error: unknown): string {
  if (typeof error === "string") return error;
  if (error instanceof Error) return error.message;
  return String(error);
}
