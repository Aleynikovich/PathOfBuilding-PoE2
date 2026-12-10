// The tooltip of the gem under the pointer, in the game's style: the gem's name plate, then PoB's own lines for it.
// It floats in the window the socket is in (a pane can be popped out into its own window), above or below the
// socket, inside that window, and never takes the pointer.

import { useLayoutEffect, useRef, type ReactNode } from "react";
import { createPortal } from "react-dom";
import type { Gem } from "../../api";
import { PobText } from "../../text/PobText";
import { levelText, tidyLines } from "./model";

export interface Tip {
  gem: Gem;
  /** The socket or icon it belongs to: the tooltip goes into that element's window, beside it. */
  anchor: Element;
  /** What a click and a right-click do there, or where a granted skill comes from. */
  hint?: string;
}

/** Room left between the tooltip and the socket, and the window's edges. */
const GAP = 6;
const EDGE = 8;

export function GemTooltip({ tip }: { tip: Tip }): ReactNode {
  const box = useRef<HTMLDivElement>(null);
  const { gem, anchor, hint } = tip;
  const doc = anchor.ownerDocument;

  // Placed before it is painted: above the group's sockets, else below them (never over the other sockets, which
  // the pointer may go to next), else beside the socket; always inside the window
  useLayoutEffect(() => {
    const element = box.current;
    if (!element) return;
    const view = doc.documentElement;
    const width = view.clientWidth;
    const height = view.clientHeight;
    const at = anchor.getBoundingClientRect();
    const band = (anchor.closest(".sk-gems") ?? anchor).getBoundingClientRect();
    const w = element.offsetWidth;
    const h = element.offsetHeight;
    const clamp = (value: number, low: number, high: number) => Math.max(low, Math.min(value, high));
    let left = clamp(at.left, EDGE, width - w - EDGE);
    let top: number;
    if (band.top - GAP - h >= EDGE) top = band.top - GAP - h;
    else if (band.bottom + GAP + h <= height - EDGE) top = band.bottom + GAP;
    else {
      if (at.right + GAP + w <= width - EDGE) left = at.right + GAP;
      else if (at.left - GAP - w >= EDGE) left = at.left - GAP - w;
      top = clamp(at.top + at.height / 2 - h / 2, EDGE, height - h - EDGE);
    }
    element.style.left = `${Math.round(left)}px`;
    element.style.top = `${Math.round(Math.max(EDGE, top))}px`;
    element.style.visibility = "visible";
  }, [anchor, doc, gem, hint]);

  const lines = gem.lines ? tidyLines(gem.lines, gem.name) : null;
  const level = levelText(gem);

  return createPortal(
    <div ref={box} role="tooltip" className="tt r-gem tt-gem sk-tip" style={{ visibility: "hidden" }}>
      <div className="plate">
        <span>
          <span>
            <b>{gem.name}</b>
          </span>
        </span>
      </div>
      <div className="tt-body">
        {lines && lines.length > 0 ? (
          lines.map((line, index) =>
            line ? (
              <p key={index} className={line[1] >= 22 ? "h" : line[1] <= 14 ? "small" : undefined}>
                <PobText text={line[0]} />
              </p>
            ) : (
              <div key={index} className="tt-sep" />
            ),
          )
        ) : (
          <>
            <p className="tags">{gem.support ? "Support" : "Skill"}</p>
            {level && <p>{level}</p>}
            <p className="desc">PoB has no data for this gem.</p>
          </>
        )}
      </div>
      {(!gem.enabled || hint) && (
        <div className="sk-tip-foot">
          {!gem.enabled && <p className="off">Disabled: PoB leaves it out of the build&rsquo;s numbers.</p>}
          {hint && <p>{hint}</p>}
        </div>
      )}
    </div>,
    doc.body,
  );
}
