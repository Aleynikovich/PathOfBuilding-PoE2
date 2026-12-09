import type { SkillGroup } from "../api";
import { PobText, plainText } from "../text/PobText";

interface Props {
  skills: SkillGroup[];
  busy: boolean;
  onMainSkill(index: number): void;
}

/** The skill groups of the build, each with its gems, as PoB's Skills tab lists them. */
export function SkillsView({ skills, busy, onMainSkill }: Props) {
  if (skills.length === 0) return <p className="empty-view">This build has no skills.</p>;
  return (
    <div className="cards">
      {skills.map((group) => (
        <section key={group.index} className={`card${group.main ? " main" : ""}${group.enabled ? "" : " off"}`}>
          <header className="card-head">
            <h2>{plainText(group.label) || `Group ${group.index}`}</h2>
            {group.slot && <span className="card-sub">{group.slot}</span>}
            {group.main ? <span className="tag">Main skill</span> : <button className="btn small" disabled={busy || !group.enabled} onClick={() => onMainSkill(group.index)}>Make main</button>}
          </header>
          <ul className="gems">
            {group.gems.map((gem, index) => (
              <li key={index} className={`gem${gem.support ? " support" : ""}${gem.enabled ? "" : " off"}`}>
                <span className="gem-name"><PobText text={`${gem.color ?? ""}${gem.name}`} /></span>
                <span className="gem-level">{gem.level !== undefined ? `Lv ${gem.level}` : ""}{gem.quality ? ` · ${gem.quality}%` : ""}</span>
              </li>
            ))}
          </ul>
        </section>
      ))}
    </div>
  );
}
