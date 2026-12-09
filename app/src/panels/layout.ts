// The panes of the workspace, how they are arranged to start with, and the arrangement the user has saved.

import { Orientation, type SerializedDockview } from "dockview-react";

export type PaneId = "stats" | "gear" | "tree" | "skills" | "power" | "calcs" | "config";

export const PANES: PaneId[] = ["stats", "gear", "tree", "skills", "power", "calcs", "config"];

export const PANE_TITLE: Record<PaneId, string> = {
  stats: "Stats",
  gear: "Gear",
  tree: "Tree",
  skills: "Skills",
  power: "Best next nodes",
  calcs: "Calcs",
  config: "Config",
};

/** The name panes are registered under with the dock (see Workspace.tsx). */
export const PANE_COMPONENT = "pane";

interface Column {
  /** Pixels to start with; null for the column that takes what is left. */
  width: number | null;
  /** The panes of the column's upper (or only) box. More than one share it as tabs. */
  top: PaneId[];
  bottom?: PaneId[];
  /** Height of the lower box to start with. */
  bottomHeight?: number;
}

interface Layout {
  name: string;
  /** Used when the workspace is at least this wide. */
  from: number;
  columns: Column[];
}

const STATS: Column = { width: 268, top: ["stats"] };

/**
 * Widest first. On a wide screen every part of the build has its own box; with less room, parts share a box
 * as tabs. The tree always has a box of its own.
 */
const LAYOUTS: Layout[] = [
  {
    name: "ultra",
    from: 4168,
    columns: [
      STATS,
      { width: 430, top: ["gear"] },
      { width: 380, top: ["skills"] },
      { width: null, top: ["tree"] },
      { width: 360, top: ["power"] },
      { width: 560, top: ["calcs"] },
      { width: 460, top: ["config"] },
    ],
  },
  {
    name: "wide",
    from: 2968,
    columns: [
      STATS,
      { width: 400, top: ["gear"] },
      { width: null, top: ["tree"], bottom: ["skills"], bottomHeight: 270 },
      { width: 348, top: ["power"] },
      { width: 430, top: ["calcs"] },
      { width: 430, top: ["config"] },
    ],
  },
  {
    name: "large",
    from: 2268,
    columns: [
      STATS,
      { width: 390, top: ["gear"] },
      { width: null, top: ["tree"], bottom: ["skills"], bottomHeight: 250 },
      { width: 348, top: ["power"] },
      { width: 420, top: ["calcs"], bottom: ["config"], bottomHeight: 520 },
    ],
  },
  {
    name: "desk",
    from: 1768,
    columns: [
      STATS,
      { width: 360, top: ["gear", "skills"] },
      { width: null, top: ["tree"] },
      { width: 380, top: ["power", "calcs", "config"] },
    ],
  },
  {
    name: "small",
    from: 0,
    columns: [
      STATS,
      { width: null, top: ["tree"] },
      { width: 380, top: ["power", "gear", "skills", "calcs", "config"] },
    ],
  },
];

export const MIN_WIDTH = 220;
export const MIN_TREE = 320;
export const MIN_HEIGHT = 110;

/** Which of the arrangements a workspace of this width starts with. */
export function layoutName(width: number): string {
  return (LAYOUTS.find((layout) => width >= layout.from) ?? LAYOUTS[LAYOUTS.length - 1]).name;
}

/** The width a pane's column starts with on the widest screen: what it gets when it is added back. */
export function defaultWidth(pane: PaneId): number {
  return LAYOUTS[0].columns.find((column) => column.top.includes(pane))?.width ?? 520;
}

function panelState(pane: PaneId): SerializedDockview["panels"][string] {
  return {
    id: pane,
    contentComponent: PANE_COMPONENT,
    title: PANE_TITLE[pane],
    // The tree's canvases stay in the page while another tab is in front of them
    renderer: pane === "tree" ? "always" : undefined,
    minimumWidth: pane === "tree" ? MIN_TREE : MIN_WIDTH,
    minimumHeight: MIN_HEIGHT,
  };
}

/** The arrangement a workspace of this size starts with, in the form the dock loads. */
export function defaultLayout(width: number, height: number): SerializedDockview {
  const layout = LAYOUTS.find((entry) => width >= entry.from) ?? LAYOUTS[LAYOUTS.length - 1];
  const fixed = layout.columns.filter((column) => column.width !== null);
  // What the fixed columns may take together, leaving the tree its minimum
  const room = Math.max(width - MIN_TREE, fixed.length * MIN_WIDTH);
  const wanted = fixed.reduce((sum, column) => sum + column.width!, 0);
  const squeeze = Math.min(1, room / wanted);
  const widths = layout.columns.map((column) => (column.width === null ? null : Math.max(MIN_WIDTH, Math.floor(column.width * squeeze))));
  const taken = widths.reduce<number>((sum, value) => sum + (value ?? 0), 0);

  let group = 0;
  const box = (panes: PaneId[], size: number) => ({ type: "leaf" as const, size, data: { id: `box-${++group}`, views: panes, activeView: panes[0] } });
  const columns = layout.columns.map((column, index) => {
    const columnWidth = widths[index] ?? Math.max(MIN_TREE, width - taken);
    if (!column.bottom) return box(column.top, columnWidth);
    const lower = Math.min(Math.max(column.bottomHeight ?? 240, MIN_HEIGHT), Math.max(MIN_HEIGHT, height - 160));
    return { type: "branch" as const, size: columnWidth, data: [box(column.top, height - lower), box(column.bottom, lower)] };
  });

  return {
    grid: { root: { type: "branch", data: columns, size: height }, width, height, orientation: Orientation.HORIZONTAL },
    panels: Object.fromEntries(PANES.map((pane) => [pane, panelState(pane)])),
  };
}

/** Where a pane that was closed goes back in: next to the open pane that is nearest to it in the widest arrangement. */
export function neighbour(pane: PaneId, open: ReadonlySet<PaneId>): { pane: PaneId; side: "left" | "right" } | null {
  const order = LAYOUTS[0].columns.map((column) => column.top[0]);
  const at = order.indexOf(pane);
  for (let distance = 1; distance < order.length; distance++) {
    const before = order[at - distance];
    if (before && open.has(before)) return { pane: before, side: "right" };
    const after = order[at + distance];
    if (after && open.has(after)) return { pane: after, side: "left" };
  }
  return null;
}

// --- the saved arrangement ---

const LAYOUT_KEY = "pob.layout.v1";
/** The sizes of the workspace this replaces, from before it had a dock. */
const OLD_SIZES_KEY = "pob.workspace";

let popouts = 0;

const POPOUT_PAGE = "/popout.html";

/** A name for a new pop-out window, which the app (popout.rs) turns into the window's label. */
export function popoutUrl(): string {
  popouts += 1;
  return `${POPOUT_PAGE}?id=${Date.now().toString(36)}${popouts.toString(36)}`;
}

/** The name in an address made by `popoutUrl`; null for any other address. */
export function popoutId(url: string): string | null {
  const address = new URL(url, location.href);
  return address.origin === location.origin && address.pathname === POPOUT_PAGE ? address.searchParams.get("id") : null;
}

/** The arrangement the user left, or null when there is none that this version can show. */
export function loadLayout(): SerializedDockview | null {
  localStorage.removeItem(OLD_SIZES_KEY);
  try {
    const saved = JSON.parse(localStorage.getItem(LAYOUT_KEY) ?? "null") as SerializedDockview | null;
    if (!saved?.grid || !saved.panels) return null;
    // A pane this version doesn't have would be an empty box
    if (Object.keys(saved.panels).some((id) => !PANES.includes(id as PaneId))) return null;
    for (const pane of Object.keys(saved.panels)) saved.panels[pane] = { ...saved.panels[pane], ...panelState(pane as PaneId) };
    // Every window gets a name of its own, also when two copies of the page ask for the same one (as React does in development)
    for (const popout of saved.popoutGroups ?? []) popout.url = popoutUrl();
    return saved;
  } catch {
    return null;
  }
}

export function saveLayout(layout: SerializedDockview): void {
  localStorage.setItem(LAYOUT_KEY, JSON.stringify(layout));
}

export function forgetLayout(): void {
  localStorage.removeItem(LAYOUT_KEY);
}
