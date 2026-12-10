// How the Stash draws its items: a grid of the game's inventory cells with each item at its size in cells (the build's
// items, the shared ones), or rows with the item's picture and name for the long lists to pick from (uniques,
// templates), of which only the rows in sight and a screenful either side are in the page.

import { memo, useLayoutEffect, useMemo, useRef, useState, type CSSProperties, type DragEvent, type MouseEvent, type ReactNode, type RefObject } from "react";
import type { ItemRef, StashItem } from "../../api";
import { number } from "../../format";
import { GameImg, UI_PICTURES, useGameArt } from "../../gameart";
import { rarityOf } from "../gear/model";
import { pack, type StashTab } from "./model";

/** One item of a list, as the pane passes it around: how requests name it, and what draws it. */
export interface Entry {
  ref: ItemRef;
  key: string;
  item: StashItem;
  from: StashTab;
  /** Words a screen reader says after the name: "equipped in Ring 1", "unused". */
  note?: string;
  /** Classes for its state: " is-equipped", " is-unused". */
  state?: string;
}

/** What a cell does with the pointer and the keyboard; the pane decides what that means. */
export interface Acts {
  /** The item under the pointer, or with the keyboard's focus; null when it left. */
  point(entry: Entry | null, at: Element | null): void;
  click(entry: Entry, event: MouseEvent): void;
  dragStart(entry: Entry, event: DragEvent): void;
  dragEnd(): void;
}

/** The text of an item without a picture: its name in its rarity's colour. */
function ItemWords({ item }: { item: StashItem }) {
  return (
    <span className="item-text">
      {item.title ?? item.name}
      {item.title && item.base && <small>{item.base}</small>}
    </span>
  );
}

function cellProps(entry: Entry, acts: Acts) {
  return {
    "data-item": entry.key,
    draggable: true,
    onPointerEnter: (event: { currentTarget: Element }) => acts.point(entry, event.currentTarget),
    onPointerLeave: () => acts.point(null, null),
    onFocus: (event: { currentTarget: Element }) => acts.point(entry, event.currentTarget),
    onBlur: () => acts.point(null, null),
    onClick: (event: MouseEvent) => acts.click(entry, event),
    onDragStart: (event: DragEvent) => acts.dragStart(entry, event),
    onDragEnd: () => acts.dragEnd(),
  };
}

function label(entry: Entry): string {
  const { item } = entry;
  return `${item.title ? `${item.title}, ${item.base ?? ""}` : item.name}${item.corrupted ? ", corrupted" : ""}${entry.note ? `, ${entry.note}` : ""}`;
}

/** The size in cells an item takes: its base's, from the game's data; 2 by 2 for a base the game's data hasn't got,
 *  or without the game, so that its name fits. */
function cellsOf(size: { w?: number; h?: number } | null): [number, number] {
  return size?.w && size.h ? [size.w, size.h] : [2, 2];
}

const GridCell = memo(function GridCell({ entry, acts, left, top, width, height, held, pointed }: { entry: Entry; acts: Acts; left: number; top: number; width: number; height: number; held: boolean; pointed: boolean }) {
  const art = useGameArt();
  const picture = art.item(entry.item.baseId, entry.item.title);
  return (
    <button
      type="button"
      className={`st-item r-${rarityOf(entry.item)}${entry.state ?? ""}${held ? " is-held" : ""}${pointed ? " is-hover" : ""}${entry.item.corrupted ? " is-corrupted" : ""}`}
      style={{ left, top, width, height }}
      aria-label={label(entry)}
      aria-pressed={held}
      {...cellProps(entry, acts)}
    >
      <GameImg path={picture?.path} fallback={<ItemWords item={entry.item} />} />
    </button>
  );
});

/** The grid's cells: one picture of the game's inventory square, repeated, each cropped to the square inside the file. */
function Cells({ columns, rows, size }: { columns: number; rows: number; size: number }) {
  const art = useGameArt();
  const cell = art.ui(UI_PICTURES.cell);
  const width = columns * size;
  const height = rows * size;
  if (!cell) return <div className="st-cells noart-cells" style={{ width, height, backgroundSize: `${size}px ${size}px` }} aria-hidden="true" />;
  // InventorySquare is 104 by 104 with the square in the first 94
  const whole = (size * 104) / 94;
  return (
    <svg className="st-cells" width={width} height={height} aria-hidden="true">
      <defs>
        <pattern id="st-cell" width={size} height={size} patternUnits="userSpaceOnUse">
          <image href={cell} width={whole} height={whole} preserveAspectRatio="none" />
        </pattern>
      </defs>
      <rect width={width} height={height} fill="url(#st-cell)" />
    </svg>
  );
}

/** The width of an element's content, followed as it changes. */
function useWidth(ref: RefObject<HTMLElement | null>): number {
  const [width, setWidth] = useState(0);
  useLayoutEffect(() => {
    const element = ref.current;
    if (!element) return;
    const measure = () => {
      const style = element.ownerDocument.defaultView?.getComputedStyle(element);
      const padding = style ? parseFloat(style.paddingLeft) + parseFloat(style.paddingRight) : 0;
      setWidth(Math.max(0, element.clientWidth - padding));
    };
    measure();
    const observer = new ResizeObserver(measure);
    observer.observe(element);
    return () => observer.disconnect();
  }, [ref]);
  return width;
}

/**
 * Items in the game's stash grid, in their order, each at the first place from the top left where it fits. The cells
 * are as big as fit twelve across, between 30 and 52 pixels; a wider pane has more columns.
 */
export function StashGrid({ entries, acts, held, pointed, empty }: { entries: Entry[]; acts: Acts; held: string | null; pointed: string | null; empty: ReactNode }) {
  const art = useGameArt();
  const box = useRef<HTMLDivElement>(null);
  const width = useWidth(box);
  const size = Math.floor(Math.min(52, Math.max(30, width / 12)));
  const columns = Math.max(4, Math.floor(width / size));
  const { placed, rows } = useMemo(() => pack(entries, (entry) => cellsOf(art.item(entry.item.baseId, entry.item.title)), columns), [entries, art, columns]);
  // A grid at least as tall as it is wide, as the game's stash is, and a row more than its items need
  const shownRows = Math.max(rows + 1, Math.min(columns, 12));
  return (
    <div ref={box} className="st-grid-box">
      {entries.length === 0 && <p className="st-empty">{empty}</p>}
      {width > 0 && (
        <div className="st-grid" style={{ width: columns * size, height: shownRows * size, "--c": `${size}px` } as CSSProperties} role="group">
          <Cells columns={columns} rows={shownRows} size={size} />
          {placed.map(({ item: entry, x, y, w, h }) => (
            <GridCell
              key={entry.key}
              entry={entry}
              acts={acts}
              left={x * size}
              top={y * size}
              width={w * size}
              height={h * size}
              held={entry.key === held}
              pointed={entry.key === pointed}
            />
          ))}
        </div>
      )}
    </div>
  );
}

/** The height of a row of a long list, in pixels: one inventory cell and a little. */
export const ROW = 42;
/** Rows drawn beyond either edge of what is in sight, so that a scroll finds them drawn, their pictures loaded. */
const OVERSCAN = 12;

const Row = memo(function Row({ entry, acts, top, value, valueTitle, held, pointed }: { entry: Entry; acts: Acts; top: number; value?: string; valueTitle?: string; held: boolean; pointed: boolean }) {
  const art = useGameArt();
  const picture = art.item(entry.item.baseId, entry.item.title);
  const { item } = entry;
  return (
    <button
      type="button"
      className={`st-row r-${rarityOf(item)}${held ? " is-held" : ""}${pointed ? " is-hover" : ""}`}
      style={{ top }}
      aria-label={label(entry)}
      aria-pressed={held}
      {...cellProps(entry, acts)}
    >
      <span className="st-thumb">
        <GameImg path={picture?.path} />
      </span>
      <span className="st-name">
        <b>{item.title ?? item.name}</b>
        {item.title && item.base && <small>{item.base}</small>}
      </span>
      {value !== undefined && (
        <span className="st-value" title={valueTitle}>
          {value}
        </span>
      )}
    </button>
  );
});

/**
 * A long list as rows, of which only those in sight (and OVERSCAN either side) are in the page. `values`, when the list
 * is sorted by a stat, holds the build's figure for it with each item, as PoB sorts by it; `valueTitle` says so. The scroller is the element given, so that the pane's toolbar stays.
 */
export function StashRows({ entries, acts, values, valueTitle, held, pointed, scroller, empty }: { entries: Entry[]; acts: Acts; values?: Map<string, number | null>; valueTitle?: string; held: string | null; pointed: string | null; scroller: RefObject<HTMLDivElement | null>; empty: ReactNode }) {
  const [view, setView] = useState({ first: 0, count: 30 });
  const list = useRef<HTMLDivElement>(null);
  useLayoutEffect(() => {
    const element = scroller.current;
    if (!element) return;
    const look = () => {
      const offset = list.current?.offsetTop ?? 0;
      const first = Math.max(0, Math.floor((element.scrollTop - offset) / ROW));
      const count = Math.ceil(element.clientHeight / ROW) + 1;
      // Only a change of the rows in sight draws again: scrolling within a row costs nothing
      setView((now) => (now.first === first && now.count === count ? now : { first, count }));
    };
    look();
    element.addEventListener("scroll", look, { passive: true });
    const observer = new ResizeObserver(look);
    observer.observe(element);
    return () => {
      element.removeEventListener("scroll", look);
      observer.disconnect();
    };
  }, [scroller]);
  const from = Math.max(0, view.first - OVERSCAN);
  const to = Math.min(entries.length, view.first + view.count + OVERSCAN);
  if (entries.length === 0) return <p className="st-empty">{empty}</p>;
  return (
    <div ref={list} className="st-rows" style={{ height: entries.length * ROW }} role="group">
      {entries.slice(from, to).map((entry, index) => {
        const value = values?.get(entry.item.name);
        return (
          <Row
            key={entry.key}
            entry={entry}
            acts={acts}
            top={(from + index) * ROW}
            value={values ? (value === null || value === undefined ? "–" : number(value)) : undefined}
            valueTitle={valueTitle}
            held={entry.key === held}
            pointed={entry.key === pointed}
          />
        );
      })}
    </div>
  );
}
