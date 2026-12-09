import { useEffect, useMemo, useState } from "react";
import type { ItemSlot } from "../api";
import { PobText, plainText } from "../text/PobText";
import "./gear.css";

type Line = [text: string, size: number] | false;

const RARITIES = new Set(["normal", "magic", "rare", "unique", "relic"]);

/** The class that gives an item's name PoB's colour for its rarity. */
function rarityClass(item: ItemSlot): string {
  const rarity = (item.rarity ?? "").toLowerCase();
  return `gear-rarity-${RARITIES.has(rarity) ? rarity : "normal"}`;
}

/** PoB's tooltip for an item, split into the item itself and what the build would gain or lose by it. */
function splitTooltip(lines: Line[]) {
  // PoB's hints about its own keys don't apply here
  const kept = lines.filter((line) => !line || !plainText(line[0]).startsWith("Tip:"));
  // The tooltip ends with what the build loses without the item, or gains by equipping it
  const cut = kept.findIndex((line) => line && /^(Removing|Equipping) this item/.test(plainText(line[0])));
  const head = cut < 0 ? undefined : kept[cut];
  // One separator where dropping the tips left two in a row, none at either end
  const text = (cut < 0 ? kept : kept.slice(0, cut)).filter((line, index, all) => line || (index > 0 && all[index - 1] !== false));
  while (text.length > 0 && text[text.length - 1] === false) text.pop();
  const effect = cut < 0 ? [] : kept.slice(cut + 1).filter((line): line is [string, number] => Boolean(line));
  const equipping = head ? plainText(head[0]).startsWith("Equipping") : false;
  return { text, effect, equipping };
}

/** One item in the words of PoB's own tooltip, with what the build would be like without it. */
function Details({ item }: { item: ItemSlot }) {
  const { text, effect, equipping } = useMemo(() => splitTooltip(item.lines), [item.lines]);
  return (
    <div className="gear-details">
      <header className="gear-head">
        <span>{item.label}</span>
        {!item.active && <span>Not in use</span>}
      </header>
      <div className="gear-text">
        {text.map((line, index) => line
          ? <p key={index} className={line[1] >= 20 ? "gear-title" : line[1] <= 14 ? "gear-small" : "gear-line"}><PobText text={line[0]} /></p>
          : <hr key={index} className="gear-rule" />)}
      </div>
      {effect.length > 0 && (
        <section className="gear-without">
          <h3>{equipping ? "With it" : "Without it"}</h3>
          {effect.map((line, index) => <p key={index}><PobText text={line[0]} /></p>)}
        </section>
      )}
    </div>
  );
}

/** Everything the build has equipped, one row each, and the item under the pointer or picked, in full. */
export function GearPane({ items }: { items: ItemSlot[] }) {
  const [pinned, setPinned] = useState<string | null>(null);
  const [hovered, setHovered] = useState<string | null>(null);

  // The items are replaced after every edit: the pin stays with its slot while the slot is there
  useEffect(() => {
    if (pinned !== null && !items.some((item) => item.slot === pinned)) setPinned(null);
  }, [items, pinned]);

  if (items.length === 0) return <p className="gear-empty">This build has no items.</p>;

  const shown = items.find((item) => item.slot === hovered) ?? items.find((item) => item.slot === pinned) ?? items[0];

  return (
    <div className="gear">
      <div className="gear-list" aria-label="Equipped items" onPointerLeave={() => setHovered(null)}>
        {items.map((item) => (
          <button
            key={item.slot}
            className={`gear-row${item === shown ? " gear-shown" : ""}${item.slot === pinned ? " gear-pinned" : ""}${item.active ? "" : " gear-off"}`}
            aria-pressed={item.slot === pinned}
            title={item.name}
            onPointerEnter={() => setHovered(item.slot)}
            onClick={() => setPinned(item.slot)}
          >
            <span className="gear-slot">{item.label}</span>
            <span className={`gear-name ${rarityClass(item)}`}>
              {item.title ?? item.name}
              {item.title && item.base && <span className="gear-base">{item.base}</span>}
            </span>
          </button>
        ))}
      </div>
      {/* A new item starts at its top; the same item after an edit keeps its place */}
      <Details key={shown.slot} item={shown} />
    </div>
  );
}
