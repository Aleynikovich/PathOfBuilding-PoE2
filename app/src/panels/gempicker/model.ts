// The gem picker's sums and words: which gems a socket can take, what each would change, how they are grouped.
// Nothing here draws; GemPicker.tsx does.

import type { GemInfo, GemPower, GemRow, GemTab, SkillGroup } from "../../api";

/** The picker's three kinds of gem, as the game's Skill / Spirit / Support buttons. */
export type Category = "active" | "spirit" | "support";

export const CATEGORY_LABEL: Record<Category, string> = { active: "Skill", spirit: "Spirit", support: "Support" };
export const CATEGORY_TITLE: Record<Category, string> = { active: "Skill Gems", spirit: "Spirit Gems", support: "Support Gems" };

/** The tab the list shows: one of the game's (its id), or the window's two extra tabs. */
export type TabKey = string;
export const EQUIPPED: TabKey = "@equipped";
export const ALL: TabKey = "@all";

/**
 * The order the game's Gemcutting window shows its tabs in (both screenshots of it agree: Elemental, Occult, Primal,
 * Flail, Mace, Axe, Crossbow, Sword, Spear, Bow, Quarterstaff, Dagger). The game's data lists them in another order
 * (its class table's), so they are put in this one by their ids; a tab this list doesn't know goes last.
 */
const WINDOW_ORDER = ["Sorceress", "Witch", "Druid", "Templar", "Brute", "Marauder", "Mercenary", "Gladiator", "Huntress", "Ranger", "Monk", "Assassin"];

export function windowOrder(tabs: readonly GemTab[]): GemTab[] {
  const rank = (tab: GemTab) => {
    const at = WINDOW_ORDER.indexOf(tab.id);
    return at < 0 ? WINDOW_ORDER.length + tabs.indexOf(tab) : at;
  };
  return [...tabs].sort((a, b) => rank(a) - rank(b));
}

/** What the socket is, worked out from the props. */
export interface SocketInfo {
  group: SkillGroup | null;
  /** The gem in the socket now; absent for a new socket and a new group. */
  current: SkillGroup["gems"][number] | null;
  /** The first gem of a new skill group. */
  newGroup: boolean;
  /** One past the group's last gem. */
  newSocket: boolean;
  /** The socket's group is the one the sidebar's numbers are for. */
  inMain: boolean;
  /** The build's main skill gem (the main group's first active gem). */
  mainGem: SkillGroup["gems"][number] | null;
}

export function socketInfo(skills: readonly SkillGroup[], group: number | "new", slot: number): SocketInfo {
  const main = skills.find((each) => each.main) ?? null;
  const mainGem = main?.gems.find((gem) => !gem.support) ?? null;
  if (group === "new") return { group: null, current: null, newGroup: true, newSocket: false, inMain: false, mainGem };
  const found = skills.find((each) => each.index === group) ?? null;
  const current = found?.gems.find((gem) => gem.slot === slot) ?? null;
  return { group: found, current, newGroup: false, newSocket: !!found && !current && slot > found.gems.length, inMain: !!found?.main, mainGem };
}

/**
 * What the socket holds, in a form that tells whether it is still the socket a picker was opened for (an undo or a
 * gem taken out, in another window, moves the gems under it). Null when there is no such socket: its group is gone,
 * or the slot is neither a gem's nor the group's next one.
 */
export function socketHolds(info: SocketInfo, slot: number): string | null {
  if (info.newGroup) return "a new group";
  if (!info.group) return null;
  if (info.current) return `gem ${info.current.id ?? ""} ${info.current.name}`;
  return slot === info.group.gems.length + 1 ? "a new socket" : null;
}

/** A group's name for people: PoB's label, else its first skill's name. */
export function groupName(group: SkillGroup | null): string {
  if (!group) return "a new group";
  const label = group.label.trim();
  return label || group.gems.find((gem) => !gem.support)?.name || group.gems[0]?.name || `group ${group.index}`;
}

/** The gems of one kind PoB's gem list offers (not the skills items or the tree give, nor legacy gems): what a ranking
 *  of that kind holds before its answer is there. */
export function candidatesOf(gems: readonly GemInfo[], category: Category): GemInfo[] {
  return gems.filter((gem) => !gem.granted && !gem.legacy && gem.kind === category);
}

// --- what a gem would change ---

/** What putting one gem into the socket would do, as the list and the tooltip say it. */
export type Verdict =
  | { kind: "pending" }
  | { kind: "unusable"; reason: string }
  /** PoB gave no finite number. */
  | { kind: "none" }
  /** In an active socket it leaves the skill with no damage, and as its own group it changes nothing. */
  | { kind: "nodamage" }
  /** No damage in the socket, but this much as a group of its own (buffs, curses, spirit gems). */
  | { kind: "own"; value: number; pct?: number; delta: number }
  | { kind: "same"; value: number }
  | Change;

/** A gem that raises or lowers the stat. `outlier`: far above every other gem, its figure is marked. */
export interface Change {
  kind: "up" | "down";
  value: number;
  pct?: number;
  delta: number;
  outlier?: boolean;
}

export interface Verdicts {
  byId: Map<string, Verdict>;
  /** The figure the bars are measured against: the largest change in % (or in the stat, when the base is 0) that
   *  isn't an outlier. */
  scale: number;
  /** The stat as the build is now. */
  base?: number;
}

/** Equal up to the last digits, as the engines are compared. */
export function same(a: number, b: number): boolean {
  return Math.abs(a - b) <= 1e-9 * Math.max(1, Math.abs(a), Math.abs(b));
}

function change(value: number, base: number | undefined): { pct?: number; delta: number } {
  const delta = value - (base ?? 0);
  return base !== undefined && base !== 0 ? { pct: (delta / Math.abs(base)) * 100, delta } : { delta };
}

/**
 * Every gem's verdict. `own`: the ranking of the same gems each in a new group of its own, asked for when the socket
 * is the main skill's: a gem that does no damage in the main skill's place is shown with what it does as a group.
 * `active`: the socket holds active gems, where 0 means "no damage of its own" rather than "all damage gone".
 * `ownPending`: `own` is asked for but not there yet: those gems wait for it rather than show "no damage".
 */
export function verdicts(ranking: GemPower | null, own: GemPower | null, active: boolean, ownPending = false): Verdicts {
  const byId = new Map<string, Verdict>();
  if (!ranking) return { byId, scale: 0 };
  const base = ranking.base;
  const ownRows = new Map<string, GemRow>((own?.rows ?? []).map((row) => [row.id, row]));
  for (const row of ranking.rows) {
    if (!row.usable) {
      byId.set(row.id, { kind: "unusable", reason: row.reason ?? "PoB says it can't be used here" });
    } else if (row.value === undefined || !Number.isFinite(row.value)) {
      byId.set(row.id, { kind: "none" });
    } else if (base !== undefined && same(row.value, base)) {
      byId.set(row.id, { kind: "same", value: row.value });
    } else if (active && row.value === 0 && (base ?? 0) > 0 && ownPending) {
      // What it does as a group of its own is still being worked out
      byId.set(row.id, { kind: "pending" });
    } else if (active && row.value === 0 && (base ?? 0) > 0) {
      const alone = ownRows.get(row.id);
      const ownBase = own?.base;
      if (alone?.usable && alone.value !== undefined && Number.isFinite(alone.value) && !(ownBase !== undefined && same(alone.value, ownBase))) {
        byId.set(row.id, { kind: "own", value: alone.value, ...change(alone.value, ownBase) });
      } else {
        byId.set(row.id, { kind: "nodamage" });
      }
    } else {
      const { pct, delta } = change(row.value, base);
      byId.set(row.id, { kind: delta > 0 ? "up" : "down", value: row.value, pct, delta });
    }
  }
  // One gem far above every other (Detonate Dead's corpse) would flatten every bar: it is marked, and left out of the scale
  const size = (verdict: Verdict) => ("delta" in verdict ? Math.abs(verdict.pct ?? verdict.delta) : 0);
  const ups = [...byId.values()].filter((verdict): verdict is Change => verdict.kind === "up").sort((a, b) => size(b) - size(a));
  if (ups.length >= 2 && size(ups[1]) > 0 && size(ups[0]) > 4 * size(ups[1])) ups[0].outlier = true;
  let scale = 0;
  for (const verdict of byId.values()) {
    if ((verdict.kind === "up" || verdict.kind === "down" || verdict.kind === "own") && !(verdict.kind === "up" && verdict.outlier)) scale = Math.max(scale, size(verdict));
  }
  return { byId, scale, base };
}

/** The width of a gem's bar in the list sorted by change, 0 to 1. */
export function barOf(verdict: Verdict, scale: number): number {
  if (verdict.kind !== "up" && verdict.kind !== "down") return 0;
  if (scale <= 0) return 0;
  return Math.min(1, Math.abs(verdict.pct ?? verdict.delta) / scale);
}

/** The engine's reasons, short enough for a gem's cell. The tooltip gives the whole reason. */
export function shortReason(reason: string): string {
  if (/main hand weapon is not usable/i.test(reason)) return "needs another weapon";
  if (/requires a shield/i.test(reason)) return "needs a shield";
  if (/cannot apply to any of the active skills/i.test(reason)) return "supports nothing here";
  const level = /requires level (\d+)/i.exec(reason);
  if (level) return `needs level ${level[1]}`;
  return reason.charAt(0).toLowerCase() + reason.slice(1);
}

// --- numbers ---

const WHOLE = new Intl.NumberFormat("en-US", { maximumFractionDigits: 0 });
const TENTHS = new Intl.NumberFormat("en-US", { minimumFractionDigits: 1, maximumFractionDigits: 1 });

/** A figure as PoB's sidebar writes it: thousands grouped, one decimal below 10,000. */
export function figure(value: number): string {
  return Math.abs(value) >= 10000 ? WHOLE.format(value) : TENTHS.format(value);
}

const MINUS = "−";

/** A change in %, signed; two decimals when it is below 0.1 %. */
export function percent(pct: number): string {
  if (pct === 0) return "\u00b10%";
  const size = Math.abs(pct);
  const text = size < 0.1 ? size.toFixed(2) : size.toFixed(1);
  return `${pct > 0 ? "+" : pct < 0 ? MINUS : "±"}${text}%`;
}

/** A change in the stat itself, signed (when the build's figure is 0, a percentage means nothing). */
export function signed(delta: number): string {
  return `${delta > 0 ? "+" : delta < 0 ? MINUS : "±"}${figure(Math.abs(delta))}`;
}

const ROMAN: [number, string][] = [[10, "X"], [9, "IX"], [5, "V"], [4, "IV"], [1, "I"]];

/** A tier as the game's plaque writes it; tier 0 (gems the game doesn't sort into a tier) is a dash. */
export function roman(tier: number | undefined): string {
  if (!tier || tier < 1) return "–";
  let rest = Math.floor(tier);
  let text = "";
  for (const [value, letters] of ROMAN) {
    while (rest >= value) {
      text += letters;
      rest -= value;
    }
  }
  return text;
}

/** Tiers in the list's order: 1 up, the gems without a tier last. */
export function tierOrder(tier: number | undefined): number {
  return tier && tier > 0 ? tier : 1000;
}

// --- search ---

/** The words a gem is found by: its name, its tags as the game writes them and as PoB names them, its type, its weapon. */
export function searchText(gem: GemInfo): string {
  return [gem.name, gem.tagString ?? "", gem.tags.join(" "), gem.gemType ?? "", gem.weapon ?? "", gem.family ?? ""].join(" | ").toLowerCase();
}

/** Every word of the query must be found; ":fire" asks for the tag itself (PoB's gem list does the same). */
export function matcher(query: string): ((gem: GemInfo, text: string) => boolean) | null {
  const words = query.trim().toLowerCase().split(/\s+/).filter(Boolean);
  if (words.length === 0) return null;
  return (gem, text) =>
    words.every((word) => (word.startsWith(":") && word.length > 1 ? gem.tags.some((tag) => tag.startsWith(word.slice(1))) : text.includes(word)));
}

// --- the list ---

export type SortMode = "tier" | "change";

/** A block of the list: a tier with its plaque, or (sorted by change) a heading. */
export interface Block {
  key: string;
  /** Sorted by tier: the plaque's text. */
  plaque?: string;
  plaqueTitle?: string;
  heading?: string;
  note?: string;
  gems: GemInfo[];
}

const byName = (a: GemInfo, b: GemInfo) => a.name.localeCompare(b.name);
const byTierThenName = (a: GemInfo, b: GemInfo) => tierOrder(a.tier) - tierOrder(b.tier) || byName(a, b);

/** The gems in tiers, each tier's gems by name, as the game's window has them. */
export function tierBlocks(gems: readonly GemInfo[]): Block[] {
  const tiers = new Map<number, GemInfo[]>();
  for (const gem of gems) {
    const tier = tierOrder(gem.tier);
    const list = tiers.get(tier);
    if (list) list.push(gem);
    else tiers.set(tier, [gem]);
  }
  return [...tiers.entries()]
    .sort((a, b) => a[0] - b[0])
    .map(([tier, list]) => ({
      key: `tier-${tier}`,
      plaque: roman(tier === 1000 ? 0 : tier),
      plaqueTitle: tier === 1000 ? "No tier" : `Tier ${tier}`,
      gems: list.sort(byName),
    }));
}

export interface ChangeWords {
  stat: string;
  /** "better than Fireball in its place", "with it in the new socket"... */
  raises: string;
  /** "Fireball" when a gem is replaced. */
  current?: string;
}

/** The gems by what they would change, best first, in the blocks the mock-up names. */
export function changeBlocks(gems: readonly GemInfo[], found: Verdicts, currentId: string | undefined, words: ChangeWords): Block[] {
  const groups: Record<Verdict["kind"], GemInfo[]> = { up: [], own: [], same: [], down: [], nodamage: [], none: [], unusable: [], pending: [] };
  for (const gem of gems) groups[found.byId.get(gem.id)?.kind ?? "pending"].push(gem);
  const value = (gem: GemInfo) => {
    const verdict = found.byId.get(gem.id);
    return verdict && "value" in verdict ? verdict.value : 0;
  };
  const byValue = (a: GemInfo, b: GemInfo) => value(b) - value(a) || byName(a, b);
  groups.up.sort(byValue);
  groups.own.sort(byValue);
  groups.down.sort(byValue);
  groups.same.sort((a, b) => Number(b.id === currentId) - Number(a.id === currentId) || byTierThenName(a, b));
  groups.nodamage.sort(byTierThenName);
  groups.none.sort(byTierThenName);
  groups.pending.sort(byTierThenName);
  // The reasons, most common first: the heading names the commonest
  const reasons = new Map<string, number>();
  for (const gem of groups.unusable) {
    const verdict = found.byId.get(gem.id);
    if (verdict?.kind === "unusable") reasons.set(verdict.reason, (reasons.get(verdict.reason) ?? 0) + 1);
  }
  const reasonRank = (gem: GemInfo) => {
    const verdict = found.byId.get(gem.id);
    return verdict?.kind === "unusable" ? -(reasons.get(verdict.reason) ?? 0) : 0;
  };
  groups.unusable.sort((a, b) => reasonRank(a) - reasonRank(b) || byTierThenName(a, b));
  const commonest = [...reasons.entries()].sort((a, b) => b[1] - a[1])[0]?.[0];
  const base = found.base;
  const blocks: Block[] = [
    { key: "pending", heading: "Working out the figures", gems: groups.pending },
    { key: "up", heading: `Raises ${words.stat}`, note: words.raises, gems: groups.up },
    {
      key: "own",
      heading: "Better as their own group",
      note: words.current ? `they do no damage in ${words.current}’s place; the figure is for a separate group` : "the figure is for a separate group",
      gems: groups.own,
    },
    { key: "same", heading: base !== undefined ? `Same as now · ${figure(base)}` : "Same as now", gems: groups.same },
    { key: "down", heading: `Lowers ${words.stat}`, gems: groups.down },
    { key: "nodamage", heading: "No damage of their own", note: "they would leave the group with nothing to hit with", gems: groups.nodamage },
    { key: "none", heading: "No number from PoB", gems: groups.none },
    { key: "unusable", heading: "Can’t be used here", note: commonest, gems: groups.unusable },
  ];
  return blocks.filter((block) => block.gems.length > 0);
}
