import type { ReactNode } from "react";
import type { EngineStatus, Summary, TreeState } from "../api";

interface Props {
  status: EngineStatus;
  name: string | null;
  summary: Summary | null;
  state: TreeState | null;
  editing: boolean;
  buildsOpen: boolean;
  /** The list of builds, shown under the Builds button while it is open. */
  builds: ReactNode;
  onBuilds(open: boolean): void;
  onUndo(): void;
  onRedo(): void;
  onReset(): void;
  onSave(): void;
}

/** The bar across the top: which build is open, and what was done to it. */
export function TopBar({ status, name, summary, state, editing, buildsOpen, builds, onBuilds, onUndo, onRedo, onReset, onSave }: Props) {
  const engines = status.state === "ready" ? `${status.engines} engines · PoB ${status.pobVersion ?? "?"}` : status.state === "failed" ? "Engines failed" : "Starting engines…";
  return (
    <header className="topbar">
      <div className="topbar-builds">
        <button className={buildsOpen ? "btn on" : "btn"} aria-expanded={buildsOpen} onClick={() => onBuilds(!buildsOpen)}>Builds</button>
        {buildsOpen && (
          <>
            <div className="scrim" onClick={() => onBuilds(false)} />
            <div className="builds-pop">{builds}</div>
          </>
        )}
      </div>
      <div className="topbar-build">
        {name && summary ? (
          <>
            <strong>{name}</strong>
            <span>{[summary.className, summary.ascendancy !== "None" ? summary.ascendancy : null, `level ${summary.level}`].filter(Boolean).join(" · ")}</span>
          </>
        ) : (
          <span>No build open</span>
        )}
      </div>
      <div className="topbar-actions">
        <button className="btn" disabled={!state?.canUndo || editing} onClick={onUndo} title="Undo (Ctrl+Z)">Undo</button>
        <button className="btn" disabled={!state?.canRedo || editing} onClick={onRedo} title="Redo (Ctrl+Y)">Redo</button>
        <button className="btn" disabled={!name || editing} onClick={onReset} title="Back to the build as it was opened">Reset</button>
        <button className="btn gold" disabled={!name} onClick={onSave} title="Write the build, with your changes, to a file PoB can open">Save as…</button>
        <span className={status.state === "failed" ? "engines bad" : "engines"} title={status.error ?? status.pobRoot ?? ""}>
          <span className={`dot ${status.state}`} />{engines}
        </span>
      </div>
    </header>
  );
}
