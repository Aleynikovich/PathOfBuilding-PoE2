// The gems of the picker's list: one cell per gem as the game's Gemcutting window draws it, with what the gem would
// change in a strip under its name. Cells are memoised: the pointer moving over the list redraws none of them.

import { memo, type CSSProperties, type ReactNode } from "react";
import type { GemInfo } from "../../api";
import { GameImg, useGameArt } from "../../gameart";
import { barOf, figure, percent, roman, shortReason, signed, type Block, type SortMode, type Verdict, type Verdicts } from "./model";

const OUTLIER_NOTE = "Far above every other gem here: PoB's figure, not checked. Its calculation may assume something the game doesn't give (a corpse, for example).";

/** The initials of a gem without a picture, in its square. */
function initials(name: string): string {
  return name
    .split(/[\s-]+/)
    .filter((word) => /^[A-Za-z]/.test(word))
    .slice(0, 2)
    .map((word) => word[0].toUpperCase())
    .join("");
}

function Icon({ gem }: { gem: GemInfo }) {
  const art = useGameArt();
  const text = <span className="gc-gem-ab">{initials(gem.name)}</span>;
  if (gem.kind === "support") {
    // The round icon of a support socket, else the gem as an item, else its initials
    const round = art.support(gem.gameId);
    const stone = art.gem(gem.gameId);
    const asStone = stone ? <GameImg path={stone} fallback={text} /> : text;
    return round ? <GameImg path={round} fallback={asStone} /> : asStone;
  }
  return <GameImg path={gem.icon} fallback={art.gem(gem.gameId) ? <GameImg path={art.gem(gem.gameId)} fallback={text} /> : text} />;
}

/** What the strip under the gem's name says. */
function Strip({ verdict, current, rankedLevel }: { verdict: Verdict | undefined; current: boolean; rankedLevel: string }): ReactNode {
  if (!verdict || verdict.kind === "pending") return <i className="wait">&hellip;</i>;
  switch (verdict.kind) {
    case "unusable":
      return (
        <>
          <b className="bang">!</b>
          <i>{shortReason(verdict.reason)}</i>
        </>
      );
    case "none":
      return <i>no number from PoB</i>;
    case "nodamage":
      return <i>no damage of its own</i>;
    case "own":
      return (
        <>
          <b className={`d ${verdict.delta > 0 ? "up" : "down"}`}>{verdict.pct !== undefined ? percent(verdict.pct) : signed(verdict.delta)}</b>
          <i>as own group</i>
        </>
      );
    case "same":
      return current ? (
        <>
          <b className="d">{figure(verdict.value)}</b>
          <i>now</i>
        </>
      ) : (
        <>
          <b className="d zero">{percent(0)}</b>
          <i>no change</i>
        </>
      );
    case "up":
    case "down":
      return (
        <>
          <b className={`d ${verdict.kind}`}>{verdict.pct !== undefined ? percent(verdict.pct) : signed(verdict.delta)}</b>
          {current && rankedLevel ? (
            <i>at {rankedLevel}</i>
          ) : verdict.kind === "up" && verdict.outlier ? (
            <i title={OUTLIER_NOTE}>&rarr; {figure(verdict.value)} ?</i>
          ) : (
            <i>&rarr; {figure(verdict.value)}</i>
          )}
        </>
      );
  }
}

interface CellProps {
  gem: GemInfo;
  verdict: Verdict | undefined;
  current: boolean;
  /** "Lv 20", or "" where no level is shown (supports, the character's level). */
  level: string;
  /** "Lv 14": the level of the gem in the socket, for the current gem's corner. */
  currentLevel: string;
  /** Sorted by change: the tier plaque in the corner, and the bar. */
  sortedByChange: boolean;
  scale: number;
  putting: boolean;
}

const Cell = memo(function Cell({ gem, verdict, current, level, currentLevel, sortedByChange, scale, putting }: CellProps) {
  const unusable = verdict?.kind === "unusable";
  const bar = sortedByChange && verdict ? barOf(verdict, scale) : 0;
  const classes = ["gc-gem", unusable ? "is-unusable" : "is-usable"];
  if (current) classes.push("is-current");
  if (putting) classes.push("is-putting");
  return (
    <button type="button" className={classes.join(" ")} data-gem={gem.id} aria-describedby="gc-tip">
      {sortedByChange && <span className="plaque gc-gem-tier">{roman(gem.tier)}</span>}
      {current ? (
        <span className="gc-gem-lv now">
          In socket{currentLevel && <b>{currentLevel}</b>}
        </span>
      ) : (
        level && <span className="gc-gem-lv">{level}</span>
      )}
      <span className="gc-gem-icon">
        <Icon gem={gem} />
      </span>
      <span className="gc-gem-name">{gem.name}</span>
      <span className="gc-gem-strip">
        <Strip verdict={verdict} current={current} rankedLevel={level} />
      </span>
      {bar > 0 && <span className={`gc-gem-bar${verdict?.kind === "down" ? " down" : ""}`} style={{ "--bar": bar.toFixed(4) } as CSSProperties} />}
    </button>
  );
});

export interface GemListProps {
  blocks: Block[];
  found: Verdicts;
  currentId: string | undefined;
  currentLevel: string;
  levelOf(gem: GemInfo): string;
  sort: SortMode;
  putting: string | null;
}

/** The blocks of the list: tiers with their plaque, or the headings of the list sorted by change. */
export const GemList = memo(function GemList({ blocks, found, currentId, currentLevel, levelOf, sort, putting }: GemListProps) {
  const byChange = sort === "change";
  return (
    <>
      {blocks.map((block) => (
        <section key={block.key} className={byChange ? "tier ranked" : "tier"} aria-label={block.heading ?? block.plaqueTitle}>
          {block.plaque !== undefined && (
            <span className="plaque" title={block.plaqueTitle}>
              {block.plaque}
            </span>
          )}
          {block.heading !== undefined && (
            <h2 className="tier-head">
              {block.heading}
              <em>{block.gems.length}</em>
              {block.note && <small>{block.note}</small>}
            </h2>
          )}
          <div className="gc-gems">
            {block.gems.map((gem) => (
              <Cell
                key={gem.id}
                gem={gem}
                verdict={found.byId.get(gem.id)}
                current={gem.id === currentId}
                level={levelOf(gem)}
                currentLevel={currentLevel}
                sortedByChange={byChange}
                scale={found.scale}
                putting={putting === gem.id}
              />
            ))}
          </div>
        </section>
      ))}
    </>
  );
});
