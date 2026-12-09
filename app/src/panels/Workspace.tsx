import { useEffect, useMemo, useRef, useState, type PointerEvent, type ReactNode } from "react";

export type PaneId = "gear" | "tree" | "skills" | "power" | "calcs" | "config";

export interface Pane {
  title: string;
  /** Shown at the right end of the pane's header. */
  aside?: ReactNode;
  body: ReactNode;
}

interface Column {
  id: string;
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

/**
 * Widest first. On a wide screen every part of the build has its own box; with less room, parts share a box
 * as tabs. The tree always has a box of its own.
 */
const LAYOUTS: Layout[] = [
  {
    name: "ultra",
    from: 3900,
    columns: [
      { id: "gear", width: 430, top: ["gear"] },
      { id: "skills", width: 380, top: ["skills"] },
      { id: "tree", width: null, top: ["tree"] },
      { id: "power", width: 360, top: ["power"] },
      { id: "calcs", width: 560, top: ["calcs"] },
      { id: "config", width: 460, top: ["config"] },
    ],
  },
  {
    name: "wide",
    from: 2700,
    columns: [
      { id: "gear", width: 400, top: ["gear"] },
      { id: "tree", width: null, top: ["tree"], bottom: ["skills"], bottomHeight: 270 },
      { id: "power", width: 348, top: ["power"] },
      { id: "calcs", width: 430, top: ["calcs"] },
      { id: "config", width: 430, top: ["config"] },
    ],
  },
  {
    name: "large",
    from: 2000,
    columns: [
      { id: "gear", width: 390, top: ["gear"] },
      { id: "tree", width: null, top: ["tree"], bottom: ["skills"], bottomHeight: 250 },
      { id: "power", width: 348, top: ["power"] },
      { id: "calcs", width: 420, top: ["calcs"], bottom: ["config"], bottomHeight: 520 },
    ],
  },
  {
    name: "desk",
    from: 1500,
    columns: [
      { id: "gear", width: 360, top: ["gear", "skills"] },
      { id: "tree", width: null, top: ["tree"] },
      { id: "side", width: 380, top: ["power", "calcs", "config"] },
    ],
  },
  {
    name: "small",
    from: 0,
    columns: [
      { id: "tree", width: null, top: ["tree"] },
      { id: "side", width: 380, top: ["power", "gear", "skills", "calcs", "config"] },
    ],
  },
];

const PANES: PaneId[] = ["gear", "tree", "skills", "power", "calcs", "config"];
const SIZES_KEY = "pob.workspace";
const MIN_WIDTH = 260;
const MIN_TREE = 320;
const MIN_HEIGHT = 110;

interface Box {
  key: string;
  panes: PaneId[];
  lower: boolean;
  left: number;
  top: number;
  width: number;
  height: number;
}

/** A border between two boxes that can be dragged. */
interface Split {
  key: string;
  across: boolean;
  left: number;
  top: number;
  length: number;
  /** Which size dragging changes, what it is now, and whether dragging right or down grows it. */
  size: string;
  now: number;
  grows: boolean;
  min: number;
  max: number;
}

function loadSizes(): Record<string, number> {
  try {
    return JSON.parse(localStorage.getItem(SIZES_KEY) ?? "{}");
  } catch {
    return {};
  }
}

const clamp = (value: number, min: number, max: number) => Math.min(Math.max(value, min), Math.max(min, max));

/** Where every box and border is, for a workspace of this size. */
function arrange(layout: Layout, sizes: Record<string, number>, width: number, height: number): { boxes: Box[]; splits: Split[] } {
  const fixed = layout.columns.filter((column) => column.width !== null);
  // What the fixed columns may take together, leaving the tree its minimum
  const room = Math.max(width - MIN_TREE, fixed.length * MIN_WIDTH);
  const wanted = fixed.map((column) => clamp(sizes[`${layout.name}.${column.id}`] ?? column.width!, MIN_WIDTH, 900));
  const squeeze = Math.min(1, room / wanted.reduce((sum, value) => sum + value, 0));
  const widths = new Map(fixed.map((column, index) => [column.id, Math.max(MIN_WIDTH, Math.floor(wanted[index] * squeeze))]));
  const taken = [...widths.values()].reduce((sum, value) => sum + value, 0);
  const flexible = layout.columns.findIndex((column) => column.width === null);

  const boxes: Box[] = [];
  const splits: Split[] = [];
  let left = 0;
  layout.columns.forEach((column, index) => {
    const columnWidth = widths.get(column.id) ?? Math.max(MIN_TREE, width - taken);
    const key = `${layout.name}.${column.id}`;
    let lowerHeight = 0;
    if (column.bottom) {
      lowerHeight = clamp(sizes[`${key}.bottom`] ?? column.bottomHeight ?? 240, MIN_HEIGHT, height - 160);
      boxes.push({ key: `${key}.bottom`, panes: column.bottom, lower: true, left, top: height - lowerHeight, width: columnWidth, height: lowerHeight });
      splits.push({ key: `${key}.bottom`, across: true, left, top: height - lowerHeight, length: columnWidth, size: `${key}.bottom`, now: lowerHeight, grows: false, min: MIN_HEIGHT, max: height - 160 });
    }
    boxes.push({ key: `${key}.top`, panes: column.top, lower: false, left, top: 0, width: columnWidth, height: height - lowerHeight });

    // The border to the next column changes the one that is further from the tree, which takes up the
    // difference: that way the border stays under the pointer
    const next = layout.columns[index + 1];
    if (next) {
      const own = index < flexible ? column : next;
      const ownWidth = widths.get(own.id)!;
      splits.push({ key, across: false, left: left + columnWidth, top: 0, length: height, size: `${layout.name}.${own.id}`, now: ownWidth, grows: own === column, min: MIN_WIDTH, max: ownWidth + Math.max(0, width - taken - MIN_TREE) });
    }
    left += columnWidth;
  });
  return { boxes, splits };
}

/**
 * The build's parts side by side: each in a box with a header, the boxes arranged for the width at hand,
 * every border between them draggable. A pane keeps its place in the page whatever box it is in, so it is
 * never built anew when the arrangement changes.
 */
export function Workspace({ panes }: { panes: Record<PaneId, Pane> }) {
  const root = useRef<HTMLDivElement>(null);
  const [size, setSize] = useState<{ width: number; height: number } | null>(null);
  const [sizes, setSizes] = useState(loadSizes);
  /** The tab in front, for every box that holds several panes. */
  const [front, setFront] = useState<Record<string, PaneId>>({});
  const [dragging, setDragging] = useState<string | null>(null);

  useEffect(() => {
    const element = root.current!;
    const measure = () => setSize({ width: element.clientWidth, height: element.clientHeight });
    const observer = new ResizeObserver(measure);
    observer.observe(element);
    measure();
    return () => observer.disconnect();
  }, []);

  const layout = useMemo(() => LAYOUTS.find((entry) => (size?.width ?? 0) >= entry.from) ?? LAYOUTS[LAYOUTS.length - 1], [size?.width]);
  const { boxes, splits } = useMemo(() => (size ? arrange(layout, sizes, size.width, size.height) : { boxes: [], splits: [] }), [layout, sizes, size]);

  const drag = (split: Split) => (event: PointerEvent<HTMLDivElement>) => {
    event.preventDefault();
    const handle = event.currentTarget;
    handle.setPointerCapture(event.pointerId);
    const start = split.across ? event.clientY : event.clientX;
    let latest = sizes;
    setDragging(split.key);
    const move = (moved: globalThis.PointerEvent) => {
      const delta = (split.across ? moved.clientY : moved.clientX) - start;
      latest = { ...latest, [split.size]: clamp(split.now + (split.grows ? delta : -delta), split.min, split.max) };
      setSizes(latest);
    };
    const stop = () => {
      handle.removeEventListener("pointermove", move);
      handle.removeEventListener("pointerup", stop);
      handle.removeEventListener("pointercancel", stop);
      setDragging(null);
      localStorage.setItem(SIZES_KEY, JSON.stringify(latest));
    };
    handle.addEventListener("pointermove", move);
    handle.addEventListener("pointerup", stop);
    handle.addEventListener("pointercancel", stop);
  };

  return (
    <div className={dragging ? "workspace dragging" : "workspace"} ref={root}>
      {PANES.map((id) => {
        const box = boxes.find((entry) => entry.panes.includes(id));
        if (!box) return <section key={id} className="pane" hidden />;
        const shown = (front[box.key] ?? box.panes[0]) === id;
        return (
          <section key={id} className={box.lower ? "pane lower" : "pane"} hidden={!shown} style={{ left: box.left, top: box.top, width: box.width, height: box.height }}>
            <header className="pane-head">
              {box.panes.length > 1 ? (
                <div className="pane-tabs" role="tablist">
                  {box.panes.map((other) => (
                    <button key={other} role="tab" aria-selected={other === id} className={other === id ? "pane-tab on" : "pane-tab"} onClick={() => setFront((current) => ({ ...current, [box.key]: other }))}>
                      {panes[other].title}
                    </button>
                  ))}
                </div>
              ) : (
                <h2 className="pane-title">{panes[id].title}</h2>
              )}
              {panes[id].aside && <div className="pane-aside">{panes[id].aside}</div>}
            </header>
            <div className="pane-body">{panes[id].body}</div>
          </section>
        );
      })}
      {splits.map((split) => (
        <div
          key={split.key}
          className={`split ${split.across ? "split-y" : "split-x"}${dragging === split.key ? " on" : ""}`}
          style={split.across ? { left: split.left, top: split.top, width: split.length } : { left: split.left, top: split.top, height: split.length }}
          onPointerDown={drag(split)}
          onDoubleClick={() => setSizes((current) => {
            // Back to the size the arrangement comes with
            const { [split.size]: _, ...rest } = current;
            localStorage.setItem(SIZES_KEY, JSON.stringify(rest));
            return rest;
          })}
        />
      ))}
    </div>
  );
}
