// What the window asks of the Rust side (app/src-tauri/src/main.rs), and the shapes that come back.
// The tree shapes are the engine's own: src/Ext/Engine/Tree.lua.

import { invoke } from "@tauri-apps/api/core";
import { listen } from "@tauri-apps/api/event";

export interface EngineStatus {
  state: "starting" | "ready" | "failed";
  engines: number;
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
  /** Ascendancies PoB leaves out because another stands in their place. */
  hiddenAscendancies: string[];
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
}

export interface SkillGroup {
  index: number;
  label: string;
  slot?: string;
  enabled: boolean;
  /** The group the sidebar's numbers and node power are for. */
  main: boolean;
  gems: Gem[];
}

export interface ItemSlot {
  slot: string;
  label: string;
  /** The passive node a jewel sits in. */
  socket?: number;
  active: boolean;
  name: string;
  title?: string;
  base?: string;
  type?: string;
  rarity?: string;
  /** PoB's own tooltip: [text with colour codes, font size] per line, false for a separator. */
  lines: ([text: string, size: number] | false)[];
}

/** The parts of a build beside the tree (src/Ext/Engine/Sheet.lua). */
export interface Sheet {
  skills: SkillGroup[];
  items: ItemSlot[];
  config: ConfigSection[];
  calcs: CalcSection[];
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
  /** One file of the tree's artwork: a DDS texture, already decompressed, or a PNG. */
  treeArt: (version: string, file: string) => invoke<ArrayBuffer>("tree_art", { version, file }),
  /** Closes the window of a pane that was popped out; `id` is the one in the address the window was opened with. */
  closePopout: (id: string) => invoke<void>("close_popout", { id }),
};

/** Rust sends errors as plain text. */
export function errorText(error: unknown): string {
  if (typeof error === "string") return error;
  if (error instanceof Error) return error.message;
  return String(error);
}
