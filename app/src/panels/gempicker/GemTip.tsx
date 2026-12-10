// The tooltip for the gem under the pointer: the game's name plate, PoB's own lines for the gem (once they come), and
// what putting the gem in would change. It never takes the pointer: it floats beside the cell.

import { useLayoutEffect, useRef, type ReactNode } from "react";
import type { GemInfo } from "../../api";
import { PobText, plainText } from "../../text/PobText";
import { figure, percent, signed, type Verdict } from "./model";

export type Line = [text: string, size: number] | false;

/** Where the cell is, in the dialog's own coordinates. */
export interface Anchor {
  id: string;
  left: number;
  right: number;
  top: number;
  bottom: number;
  /** The dialog's size. */
  width: number;
  height: number;
}

/**
 * PoB's lines without what the plate already says: the name, the gem type line under it, the padding PoB leaves
 * for its own icon, and its hint about the build note. One separator between blocks, none at either end.
 */
export function tidyLines(lines: Line[], name: string): Line[] {
  const kept: Line[] = [];
  lines.forEach((line, index) => {
    if (!line) {
      if (kept.length > 0 && kept[kept.length - 1] !== false) kept.push(false);
      return;
    }
    const plain = plainText(line[0]).trim();
    if (index === 0 && plain === name) return;
    if (/build note/i.test(plain) || plain === "") return;
    kept.push([line[0].replace(/^\s+/, "").replace(/^((?:\^(?:x[0-9a-fA-F]{6}|[0-9]))+)\s+/, "$1"), line[1]]);
  });
  while (kept.length > 0 && kept[kept.length - 1] === false) kept.pop();
  return kept;
}

interface Row {
  label: string;
  value: string;
  change?: string;
  dir?: "up" | "down";
}

export interface TipWords {
  /** "Combined DPS" (or "Combined DPS of this group"). */
  stat: string;
  /** The gem in the socket, when one is replaced. */
  current?: { id: string; name: string; level?: number };
  newSocket: boolean;
  newGroup: boolean;
  base?: number;
  /** "Lv 20" for the level the ranking worked the gem out at; "" when it isn't one number. */
  level: string;
  /** That level in words, also when it isn't one number: "level 20", "the level a level 61 character uses". */
  at: string;
}

function rowsFor(gem: GemInfo, verdict: Verdict | undefined, words: TipWords): { rows: Row[]; hint: string; problem?: string } {
  const now = words.base !== undefined ? figure(words.base) : "–";
  const current = words.current;
  const isCurrent = current?.id === gem.id;
  const where = current ? `in ${current.name}’s place` : words.newGroup ? "as a new skill group" : "in the new socket";
  const nowRow: Row = { label: current && !isCurrent ? `${words.stat} now (${current.name}${current.level ? ` ${current.level}` : ""})` : `${words.stat} now`, value: now };
  const changeOf = (v: { pct?: number; delta: number }) => (v.pct !== undefined ? percent(v.pct) : signed(v.delta));
  const click = current
    ? `Click to put it in the socket in ${current.name}’s place. Undo takes it back.`
    : words.newGroup
      ? "Click to make a new skill group with it."
      : "Click to put it in the new socket.";
  if (isCurrent) {
    const rows: Row[] = [{ label: `In the socket now${current?.level ? `, level ${current.level}` : ""}`, value: now }];
    if (verdict && (verdict.kind === "up" || verdict.kind === "down")) {
      rows.push({ label: `${words.stat} at ${words.at}`, value: figure(verdict.value), change: changeOf(verdict), dir: verdict.kind });
      return { rows, hint: `Click to set it to ${words.at}.` };
    }
    return { rows, hint: "It is in the socket now." };
  }
  if (!verdict || verdict.kind === "pending") return { rows: [nowRow], hint: "Working out what it would change…" };
  switch (verdict.kind) {
    case "unusable":
      return { rows: [nowRow], hint: `${click.replace(/\.( Undo.*)?$/, "")} anyway.`, problem: verdict.reason };
    case "none":
      return { rows: [{ label: `${words.stat} ${where}`, value: "no number from PoB" }, nowRow], hint: click };
    case "nodamage":
      return { rows: [{ label: `${words.stat} ${where}`, value: "no damage of its own" }, nowRow], hint: click };
    case "own":
      return {
        rows: [
          { label: `${words.stat} as its own group`, value: figure(verdict.value), change: changeOf(verdict), dir: verdict.delta > 0 ? "up" : "down" },
          { label: `${words.stat} ${where}`, value: "no damage" },
          nowRow,
        ],
        hint: current ? `${click} For the figure above, put it in a new group instead.` : click,
      };
    case "same":
      return { rows: [{ label: `${words.stat} ${where}`, value: figure(verdict.value), change: percent(0) }, nowRow], hint: click };
    case "up":
    case "down":
      return { rows: [{ label: `${words.stat} ${where}`, value: figure(verdict.value), change: changeOf(verdict), dir: verdict.kind }, nowRow], hint: click };
  }
}

interface GemTipProps {
  gem: GemInfo;
  verdict: Verdict | undefined;
  anchor: Anchor;
  words: TipWords;
  /** PoB's lines; undefined while they are asked for, null when there are none. */
  lines: Line[] | null | undefined;
  putting: boolean;
  /** Why a click wouldn't go through now (the build is changing, the figures are for what was asked before). */
  held?: string | null;
}

const WIDTH = 330;
const GAP = 8;

export function GemTip({ gem, verdict, anchor, words, lines, putting, held }: GemTipProps): ReactNode {
  const box = useRef<HTMLDivElement>(null);

  // Beside the cell, on whichever side has room; as high as the cell, but inside the dialog. One measurement per
  // gem and per answer, written straight to the element
  useLayoutEffect(() => {
    const element = box.current;
    if (!element) return;
    const height = element.offsetHeight;
    const top = Math.max(GAP, Math.min(anchor.top, anchor.height - height - GAP));
    element.style.top = `${top}px`;
    // PoB's text that doesn't fit fades out at the bottom
    const body = element.querySelector(".tt-body");
    body?.classList.toggle("cut", body.scrollHeight > body.clientHeight + 1);
  }, [anchor, lines, verdict]);

  const right = anchor.right + GAP;
  const left = right + WIDTH <= anchor.width - GAP ? right : anchor.left - GAP - WIDTH >= GAP ? anchor.left - GAP - WIDTH : Math.max(GAP, anchor.width - WIDTH - GAP);
  const { rows, hint, problem } = rowsFor(gem, verdict, words);
  const shown = lines ? tidyLines(lines, gem.name) : null;

  return (
    <div ref={box} id="gc-tip" role="tooltip" className="tt r-gem tt-gem tt-float gc-tip" style={{ left, top: anchor.top }}>
      <div className="plate">
        <span>
          <span>
            <b>{gem.name}</b>
          </span>
        </span>
      </div>
      <div className="tt-body">
        {shown ? (
          shown.map((line, index) =>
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
            {gem.tagString && <p className="tags">{gem.tagString}</p>}
            {gem.kind !== "support" && words.level && (
              <p>
                <span className="k">Level: </span>
                {words.level.replace("Lv ", "")}
                {gem.maxLevel !== undefined && words.level === `Lv ${gem.maxLevel}` ? " (Max)" : ""}
              </p>
            )}
            {gem.tier !== undefined && gem.tier > 0 && (
              <p>
                <span className="k">Tier: </span>
                {gem.tier}
              </p>
            )}
            {gem.weapon && (
              <p>
                <span className="k">Requires: </span>
                {gem.weapon}
              </p>
            )}
            {lines === undefined && <p className="wait">&hellip;</p>}
          </>
        )}
      </div>
      <div className="tt-cmp">
        {problem && <p className="problem">Can&rsquo;t be used here: {problem}</p>}
        {rows.map((row, index) => (
          <div key={index} className="cmp-row">
            <span className="k">{row.label}</span>
            <span>{row.value}</span>
            <span className={row.dir}>{row.change ?? ""}</span>
          </div>
        ))}
        <div className="g-hint">{putting ? "Putting it in…" : held ?? hint}</div>
      </div>
    </div>
  );
}
