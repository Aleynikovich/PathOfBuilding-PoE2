import { useRef, useState } from "react";
import type { BuildEntry, BuildList as Builds, EngineStatus } from "../api";
import * as format from "../format";

interface Props {
  status: EngineStatus;
  builds: Builds | null;
  openPath: string | null;
  disabled: boolean;
  onOpen(path: string): void;
  onPickFile(): void;
  onImport(code: string): void;
  onRefresh(): void;
}

function describe(build: BuildEntry): string {
  const parts = [build.ascendancy ?? build.className, build.level ? `level ${build.level}` : null].filter(Boolean);
  return parts.join(" · ");
}

function ImportDialog({ onImport }: { onImport(code: string): void }) {
  const dialog = useRef<HTMLDialogElement>(null);
  const [code, setCode] = useState("");
  return (
    <>
      <button onClick={() => dialog.current?.showModal()}>Paste code…</button>
      <dialog ref={dialog} className="dialog" onClose={() => setCode("")}>
        <form
          method="dialog"
          onSubmit={() => {
            if (code.trim()) onImport(code);
          }}
        >
          <h2>Open a build from its code or a link</h2>
          <p>Paste a Path of Building build code (the long text PoB gives under Import/Export Build → Generate), a build's XML, or a link to a build: pobb.in, pob.codes, poe.ninja, Maxroll and the other sites PoB imports from, or a build guide that links to one. A link is downloaded when you press Open.</p>
          <textarea value={code} onChange={(event) => setCode(event.target.value)} autoFocus spellCheck={false} placeholder="eNrtfVtz..." />
          <div className="dialog-actions">
            <button type="button" onClick={() => dialog.current?.close()}>Cancel</button>
            <button type="submit" className="primary" disabled={!code.trim()}>Open</button>
          </div>
        </form>
      </dialog>
    </>
  );
}

function EngineLine({ status }: { status: EngineStatus }) {
  if (status.state === "starting") {
    return <p className="engine"><span className="spinner" />Starting the engines…</p>;
  }
  if (status.state === "failed") {
    return <p className="engine bad" title={status.error ?? ""}>The engines didn't start: {status.error}</p>;
  }
  if (status.growing) {
    return <p className="engine"><span className="spinner" />Starting the engines for node power: {status.engines} of {status.capacity} running…</p>;
  }
  const more = status.capacity > status.engines ? `, ${status.capacity} for node power` : "";
  return (
    <p className="engine" title={status.pobRoot ?? ""}>
      <span className="dot" />
      {status.engines} {status.engines === 1 ? "engine" : "engines"}{more}{status.pinned ? ", one per core" : ""} · PoB {status.pobVersion ?? "?"} · up in {format.seconds(status.bootMs)}
    </p>
  );
}

export function BuildList({ status, builds, openPath, disabled, onOpen, onPickFile, onImport, onRefresh }: Props) {
  const now = Date.now();
  const saved = builds?.builds.filter((build) => build.source !== "sample") ?? [];
  const samples = builds?.builds.filter((build) => build.source === "sample") ?? [];
  const entry = (build: BuildEntry) => (
    <li key={build.path}>
      <button className={build.path === openPath ? "build on" : "build"} disabled={disabled} onClick={() => onOpen(build.path)} title={build.path}>
        <span className="build-name">{build.name}</span>
        <span className="build-sub">
          {describe(build)}
          {build.folder && ` · ${build.folder}`}
        </span>
        {build.modified > 0 && <span className="build-when">{format.ago(build.modified, now)}</span>}
      </button>
    </li>
  );
  return (
    <aside className="sidebar">
      <div className="sidebar-head">
        <h2>Builds</h2>
        <button className="ghost" onClick={onRefresh} title="Look for builds again" aria-label="Refresh the list of builds">↻</button>
      </div>
      <div className="builds">
        {saved.length > 0 && <ul>{saved.map(entry)}</ul>}
        {builds && saved.length === 0 && (
          <p className="hint">
            No saved builds yet. PoB saves them to
            {builds.folders.map((folder) => (
              <code key={folder}>{folder}</code>
            ))}
          </p>
        )}
        {samples.length > 0 && (
          <>
            <h3>Sample</h3>
            <ul>{samples.map(entry)}</ul>
          </>
        )}
      </div>

      <div className="sidebar-actions">
        <button onClick={onPickFile} disabled={disabled}>Open file…</button>
        <ImportDialog onImport={onImport} />
      </div>
      <EngineLine status={status} />
    </aside>
  );
}
