// The tree as the window uses it: lookups built once per build, and what changes with every edit.

import type { Backdrop, Power, PowerRow, TreeArt, TreeData, TreeLink, TreeNode, TreeState } from "../api";
import type { Hue } from "./colors";
import { hueForStat } from "./colors";

export interface TreeModel {
  version: string;
  nodes: TreeNode[];
  byId: Map<number, TreeNode>;
  links: TreeLink[];
  art: TreeArt;
  classStart?: number;
}

export function buildModel(tree: TreeData): TreeModel {
  return { version: tree.version, nodes: tree.nodes, byId: new Map(tree.nodes.map((node) => [node.id, node])), links: tree.links, art: tree.art, classStart: tree.classStart };
}

/** Which nodes are drawn, which are allocated, and how to reach the rest. */
export interface TreeView {
  visible: Set<number>;
  /** Nodes PoB doesn't show until what unlocks them is allocated. */
  locked: Set<number>;
  alloc: Set<number>;
  reach: Map<number, { points: number; via?: number }>;
  /** Allocated node -> the nodes that would go with it. */
  depends: Map<number, number[]>;
  jewels: Map<number, string>;
  backdrop: Backdrop[];
  /** The build's own ascendancies: the others are drawn dimmed, as PoB does. */
  ownAscendancies: Set<string>;
}

export function buildView(model: TreeModel, state: TreeState): TreeView {
  const locked = new Set(state.locked);
  const hidden = new Set(state.hiddenAscendancies);
  const visible = new Set<number>();
  for (const node of model.nodes) {
    // PoB hides locked nodes until what unlocks them is allocated; the engine says which ascendancies to hide
    if (!locked.has(node.id) && !(node.ascendancy && hidden.has(node.ascendancy))) visible.add(node.id);
  }
  const reach = new Map<number, { points: number; via?: number }>();
  for (const [id, points, via] of state.reach) reach.set(id, { points, via });
  // Abyssal Lich's nodes are Lich's, so the build's own ascendancy can be more than one name
  const ownAscendancies = new Set<string>(state.ownAscendancies);
  if (state.ascendancy) ownAscendancies.add(state.ascendancy);
  if (state.secondaryAscendancy) ownAscendancies.add(state.secondaryAscendancy);
  return {
    visible,
    locked,
    alloc: new Set(state.alloc),
    reach,
    depends: new Map(state.depends.map(([id, ...rest]) => [id, rest])),
    jewels: new Map(state.jewels),
    backdrop: state.backdrop,
    ownAscendancies,
  };
}

/** The nodes a click on `id` would allocate, the node itself first. Empty when it can't be reached. */
export function pathTo(view: TreeView, id: number): number[] {
  const path: number[] = [];
  let at: number | undefined = id;
  // The guard is against a loop in bad data, not something PoB produces
  while (at !== undefined && path.length < 400) {
    const step = view.reach.get(at);
    if (!step) break;
    path.push(at);
    at = step.via;
  }
  return path;
}

/** How to turn a node's power into one number to rank by. */
export type Metric = "perPoint" | "path" | "node";
export type Side = "offence" | "defence";

export interface RankedNode {
  node: TreeNode;
  row: PowerRow;
  points: number;
  score: number;
}

export interface Ranking {
  /** Null is PoB's combined offence/defence view. */
  stat: string | null;
  metric: Metric;
  side: Side;
  /** Unallocated nodes that can be reached and gain something, best first. */
  rows: RankedNode[];
  /** What the heat map shows: every drawn node's share of the best score, 0 to 1. */
  fill: Map<number, number>;
  fillHue: Hue;
  /** Combined view only: the other side, drawn as a ring. */
  ring?: Map<number, number>;
  ringHue?: Hue;
  best: number;
}

function value(row: PowerRow, stat: string | null, metric: Metric, side: Side): number {
  const points = row.distance !== undefined && row.distance >= 1 ? row.distance : 1;
  if (stat === null) {
    const gain = (side === "offence" ? row.offence : row.defence) ?? 0;
    return metric === "node" ? gain : gain / points;
  }
  if (metric === "node") return row.singleStat ?? 0;
  const path = row.pathPower ?? row.singleStat ?? 0;
  return metric === "path" ? path : path / points;
}

export function rank(model: TreeModel, view: TreeView, power: Power, metric: Metric, side: Side): Ranking {
  const stat = power.stat;
  // The combined view has no whole-path numbers
  const used: Metric = stat === null && metric === "path" ? "perPoint" : metric;
  const rows: RankedNode[] = [];
  const scores = new Map<number, number>();
  const others = new Map<number, number>();
  const otherSide: Side = side === "offence" ? "defence" : "offence";
  let best = 0, otherBest = 0;
  for (const row of power.nodes) {
    const node = model.byId.get(row.id);
    if (!node || !view.visible.has(row.id) || view.alloc.has(row.id)) continue;
    const reach = view.reach.get(row.id);
    if (!reach) continue;
    const score = value(row, stat, used, side);
    if (score > 0) {
      scores.set(row.id, score);
      best = Math.max(best, score);
      rows.push({ node, row, points: reach.points, score });
    }
    if (stat === null) {
      const other = value(row, stat, used, otherSide);
      if (other > 0) {
        others.set(row.id, other);
        otherBest = Math.max(otherBest, other);
      }
    }
  }
  rows.sort((a, b) => b.score - a.score || a.points - b.points || a.node.id - b.node.id);
  const share = (values: Map<number, number>, top: number) => new Map([...values].map(([id, score]) => [id, score / top] as [number, number]));
  const sideHue: Record<Side, Hue> = { offence: "warm", defence: "cool" };
  return {
    stat,
    metric: used,
    side,
    rows,
    fill: best > 0 ? share(scores, best) : new Map(),
    fillHue: stat === null ? sideHue[side] : hueForStat(stat),
    ring: stat === null && otherBest > 0 ? share(others, otherBest) : undefined,
    ringHue: stat === null ? sideHue[otherSide] : undefined,
    best,
  };
}

/** Lower-case words of a search box; a node matches when its name or text holds every one. */
export function searchNodes(model: TreeModel, view: TreeView, query: string): Set<number> {
  const words = query.toLowerCase().split(/\s+/).filter(Boolean);
  const found = new Set<number>();
  if (words.length === 0) return found;
  for (const node of model.nodes) {
    if (!view.visible.has(node.id) || node.type === "ClassStart" || node.type === "AscendClassStart") continue;
    const text = `${node.name}\n${node.stats.join("\n")}`.toLowerCase();
    if (words.every((word) => text.includes(word))) found.add(node.id);
  }
  return found;
}
