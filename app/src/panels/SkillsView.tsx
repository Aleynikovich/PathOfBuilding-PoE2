import { useCallback, useEffect, useRef, useState, type CSSProperties, type FocusEvent, type MouseEvent, type PointerEvent } from "react";
import { api, type Edited, type Gem, type GemSocket, type SkillGroup, type Summary } from "../api";
import { number } from "../format";
import { cssUrl, useGameArt, type GameArtValue } from "../gameart";
import { plainText } from "../text/PobText";
import { GemTooltip, type Tip } from "./skills/GemTooltip";
import { attrClass, initials, leadGem, levelText, SET_NAME, sourceOf } from "./skills/model";

interface Props {
  skills: SkillGroup[];
  /** The build's numbers: the main skill's DPS is among them. */
  summary: Summary;
  /** A change is on its way to the engines: nothing else can be changed until it is back. */
  busy: boolean;
  onMainSkill(index: number): void;
  /** Opens the gem picker for a socket, in the window `from` is in. */
  onPickGem(socket: GemSocket, from: Element): void;
  /** Sends one change to the engines (`() => api.editGem(...)`, `api.removeGem`) and shows the build as it is
   *  afterwards; resolves to whether it went through. Undo takes it back. */
  onChange(action: () => Promise<Edited>): Promise<boolean>;
}

/** How long a tooltip waits before it goes, so that it doesn't blink when the pointer crosses from socket to socket. */
const HIDE_MS = 90;

/** What every socket and icon does with the tooltip. */
interface Tipping {
  show(gem: Gem, anchor: Element, hint?: string): void;
  hideSoon(): void;
  hideNow(): void;
}

function tipHandlers(tipping: Tipping, gem: Gem, hint?: string) {
  return {
    onPointerEnter: (event: PointerEvent<HTMLElement>) => {
      if (event.pointerType !== "touch") tipping.show(gem, event.currentTarget, hint);
    },
    onPointerLeave: tipping.hideSoon,
    // From the keyboard only: a click focuses the socket too, and opens the picker over it
    onFocus: (event: FocusEvent<HTMLElement>) => {
      if (event.currentTarget.matches(":focus-visible")) tipping.show(gem, event.currentTarget, hint);
    },
    onBlur: tipping.hideSoon,
  };
}

/** The skill groups of the build, drawn like the game's Skills panel: one row per group, its sockets, its supports. */
export function SkillsView({ skills, summary, busy, onMainSkill, onPickGem, onChange }: Props) {
  const art = useGameArt();
  const [tip, setTip] = useState<Tip | null>(null);
  const timer = useRef<ReturnType<typeof setTimeout> | undefined>(undefined);

  // One hide timer for every socket: leaving one and entering the next keeps the tooltip, with the next gem in it
  const [tipping] = useState<Tipping>(() => ({
    show: (gem, anchor, hint) => {
      clearTimeout(timer.current);
      setTip({ gem, anchor, hint });
    },
    hideSoon: () => {
      clearTimeout(timer.current);
      timer.current = setTimeout(() => setTip(null), HIDE_MS);
    },
    hideNow: () => {
      clearTimeout(timer.current);
      setTip(null);
    },
  }));

  useEffect(() => () => clearTimeout(timer.current), []);
  // The gems it showed may have moved: a change came back
  useEffect(() => tipping.hideNow(), [skills, tipping]);
  // Its place was measured once: a scroll or a resize leaves it behind
  useEffect(() => {
    if (!tip) return;
    const win = tip.anchor.ownerDocument.defaultView;
    const hide = () => tipping.hideNow();
    // One opened from the keyboard stays while its socket has the focus: Escape puts it away
    const escape = (event: KeyboardEvent) => {
      if (event.key === "Escape") hide();
    };
    tip.anchor.ownerDocument.addEventListener("scroll", hide, true);
    tip.anchor.ownerDocument.addEventListener("keydown", escape);
    win?.addEventListener("resize", hide);
    return () => {
      tip.anchor.ownerDocument.removeEventListener("scroll", hide, true);
      tip.anchor.ownerDocument.removeEventListener("keydown", escape);
      win?.removeEventListener("resize", hide);
    };
  }, [tip, tipping]);

  const remove = useCallback(
    (group: SkillGroup, gem: Gem) => {
      tipping.hideNow();
      // The sockets on screen may not be the build's any more while a change is on its way
      if (busy) return;
      void onChange(() => api.removeGem(group.index, gem.slot));
    },
    [busy, onChange, tipping],
  );

  // PoB's sidebar calls the main skill's own whole figure its DPS ("Total DPS inc. Ignite" and the like). A minion
  // skill's is its minion's, which is also the figure the gem picker starts from for it
  const dps = summary.stats.MinionCombinedDPS ?? summary.stats.CombinedDPS ?? 0;
  // Every skill an item in weapon set I grants is "set I only": worth saying only when the build uses another set as well
  const usesOtherSet = skills.some((group) => group.weaponSets.length === 1 && group.weaponSets[0] !== 1);

  return (
    <div className="skills" onPointerDown={tipping.hideNow}>
      {skills.map((group) => (
        <GroupRow
          key={group.index}
          group={group}
          art={art}
          busy={busy}
          dps={dps}
          showSetI={usesOtherSet}
          tipping={tipping}
          onMainSkill={onMainSkill}
          onPickGem={onPickGem}
          onRemove={remove}
        />
      ))}
      <button type="button" className="sk sk-add" onClick={(event) => onPickGem({ group: "new", slot: 1 }, event.currentTarget)}>
        <span className="sock is-empty" aria-hidden="true" />
        <span className="sk-name">Add a skill</span>
      </button>
      {tip && <GemTooltip tip={tip} />}
    </div>
  );
}

interface RowProps {
  group: SkillGroup;
  art: GameArtValue;
  busy: boolean;
  dps: number;
  /** Whether to say "set I only" too, not only "set II only" and "set III only". */
  showSetI: boolean;
  tipping: Tipping;
  onMainSkill(index: number): void;
  onPickGem(socket: GemSocket, from: Element): void;
  onRemove(group: SkillGroup, gem: Gem): void;
}

function GroupRow({ group, art, busy, dps, showSetI, tipping, onMainSkill, onPickGem, onRemove }: RowProps) {
  const lead = leadGem(group);
  const others = group.gems.filter((gem) => gem !== lead);
  const source = sourceOf(group);
  /** Explosions and thorns aren't gems: PoB gives their groups no gem slots at all. */
  const closed = group.source === "Explode" || group.source === "Thorns";
  /** What PoB won't let be changed: the gem an item or the tree put in, which is the first of its group. The other
   *  slots of such a group are the build's own, and hold the supports the player gives the granted skill. */
  const locked = (gem: Gem) => closed || (!!source && gem.slot === 1);
  const name = lead?.name ?? (plainText(group.label).trim() || "No skill gem");
  const only = group.weaponSets.length === 1 ? group.weaponSets[0] : null;
  const set = only !== null && (only !== 1 || showSetI) ? SET_NAME[only] : null;
  const pick = (slot: number) => (event: MouseEvent<HTMLElement>) => onPickGem({ group: group.index, slot }, event.currentTarget);
  const removeOn = (gem: Gem) => (event: MouseEvent<HTMLElement>) => {
    event.preventDefault();
    if (!locked(gem)) onRemove(group, gem);
  };

  /** The socket of a skill gem: the gem's colour stone in a ring (gold for the main skill). */
  const activeSocket = (gem: Gem) => {
    const off = gem.enabled ? "" : " (disabled)";
    const granted = locked(gem);
    const className = ["sock-active", attrClass(gem), granted && source?.kind === "item" ? "from-item" : "", gem.enabled ? "" : "is-off"].filter(Boolean).join(" ");
    if (granted) {
      const title = `${gem.name}${off} comes from ${source?.full}`;
      return <span key={gem.slot} className={className} role="img" aria-label={title} {...tipHandlers(tipping, gem, `Comes from ${source?.full}.`)} />;
    }
    return (
      <button
        key={gem.slot}
        type="button"
        className={className}
        aria-label={`${gem.name}${off}: click to change the skill gem, right-click to take it out`}
        onClick={pick(gem.slot)}
        onContextMenu={removeOn(gem)}
        {...tipHandlers(tipping, gem, "Click to change the skill gem. Right-click to take it out.")}
      />
    );
  };

  /** A support's socket: a ring of the support's colour around its round icon (or the gem itself, or its initials). */
  const supportSocket = (gem: Gem) => {
    const off = gem.enabled ? "" : " (disabled)";
    const icon = art.url(art.support(gem.gameId) ?? art.gem(gem.gameId));
    const className = ["sock", attrClass(gem), gem.enabled ? "" : "is-off", icon ? "" : "no-icon"].filter(Boolean).join(" ");
    const style = { "--icon": cssUrl(icon) } as CSSProperties;
    const text = <span className="gem-text">{initials(gem.name)}</span>;
    if (locked(gem)) {
      return <span key={gem.slot} className={className} style={style} role="img" aria-label={`${gem.name}${off}`} {...tipHandlers(tipping, gem)}>{text}</span>;
    }
    return (
      <button
        key={gem.slot}
        type="button"
        className={className}
        style={style}
        aria-label={`${gem.name}${off}: click to change it, right-click to take it out`}
        onClick={pick(gem.slot)}
        onContextMenu={removeOn(gem)}
        {...tipHandlers(tipping, gem, "Click to change it. Right-click to take it out.")}
      >
        {text}
      </button>
    );
  };

  const newSlot = group.gems.length + 1;
  const level = lead ? levelText(lead) : "";

  return (
    <div className={["sk", group.main ? "is-main" : "", source ? "is-granted" : "", group.enabled ? "" : "is-off"].filter(Boolean).join(" ")}>
      <div className="sk-in">
        <span
          className="sk-icon"
          role="img"
          aria-label={name}
          style={{ "--icon": cssUrl(art.url(lead?.icon)) } as CSSProperties}
          {...(lead ? tipHandlers(tipping, lead, locked(lead) ? `Comes from ${source?.full}.` : undefined) : {})}
        />
        <div className="sk-gems">
          {lead ? (
            activeSocket(lead)
          ) : !source ? (
            <button type="button" className="sock-active is-empty" title="Add a skill gem" onClick={pick(newSlot)} />
          ) : (
            <span className="sock-active is-empty" aria-hidden="true" />
          )}
          {others.map((gem) => (gem.support ? supportSocket(gem) : activeSocket(gem)))}
          {!closed && lead && <button type="button" className="sock is-empty" title="Add a support gem" onClick={pick(newSlot)} />}
        </div>
        <div className="sk-text">
          <span className={lead && !lead.enabled ? "sk-name off" : "sk-name"}>{name}</span>
          <span className="sk-meta">
            {level && <span>{level}</span>}
            {source && (
              <span className={`src src-${source.kind}`} title={source.full}>
                {source.text}
              </span>
            )}
            {set && (
              <span className="sk-set">
                <span className="plaque">{set}</span> set {set} only
              </span>
            )}
            {!group.enabled && <span className="sk-off">disabled</span>}
          </span>
        </div>
        <div className="sk-act">
          {group.main ? (
            <span className="main-mark">
              Main skill
              {dps > 0 && <b>{number(dps)} DPS</b>}
            </span>
          ) : (
            <button
              type="button"
              className="g-btn"
              disabled={busy}
              title={`Make ${name} the main skill: the build's numbers are for it`}
              onClick={() => onMainSkill(group.index)}
            >
              Set main
            </button>
          )}
        </div>
        {others.length > 0 && (
          <div className="sk-names">
            <div>
              {others.map((gem) => (
                <span key={gem.slot} className={gem.enabled ? undefined : "off"} title={gem.enabled ? gem.name : `${gem.name} (disabled)`}>
                  {gem.name}
                </span>
              ))}
            </div>
          </div>
        )}
      </div>
    </div>
  );
}
