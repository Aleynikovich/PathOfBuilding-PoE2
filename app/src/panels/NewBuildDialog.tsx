import { useRef, useState } from "react";
import { api, type ClassChoice } from "../api";

/** "New build…": PoB's New, with its class and ascendancy drop-downs, in a dialog like the code one. */
export function NewBuildDialog({ disabled, onCreate }: { disabled: boolean; onCreate(className: string, ascendancy: string): void }) {
  const dialog = useRef<HTMLDialogElement>(null);
  const [classes, setClasses] = useState<ClassChoice[]>([]);
  const [className, setClassName] = useState("");
  const [ascendancy, setAscendancy] = useState("");
  const [error, setError] = useState<string | null>(null);
  const chosen = classes.find((choice) => choice.name === className);

  const open = () => {
    dialog.current?.showModal();
    // The classes only change with the game version: ask once
    if (classes.length === 0) {
      api.buildClasses().then(
        (list) => {
          setClasses(list);
          setClassName(list[0]?.name ?? "");
          setError(null);
        },
        (e) => setError(String(e)),
      );
    }
  };

  return (
    <>
      <button onClick={open} disabled={disabled}>New build…</button>
      <dialog ref={dialog} className="dialog" onClose={() => setAscendancy("")}>
        <form
          method="dialog"
          onSubmit={() => {
            if (className) onCreate(className, ascendancy);
          }}
        >
          <h2>New build</h2>
          <p>An empty build of the class and ascendancy you choose.</p>
          {error && <p className="bad">{error}</p>}
          <div className="dialog-fields">
            <label>
              Class
              <select
                value={className}
                onChange={(event) => {
                  setClassName(event.target.value);
                  setAscendancy("");
                }}
              >
                {classes.map((choice) => (
                  <option key={choice.name}>{choice.name}</option>
                ))}
              </select>
            </label>
            <label>
              Ascendancy
              <select value={ascendancy} onChange={(event) => setAscendancy(event.target.value)}>
                <option value="">None</option>
                {chosen?.ascendancies.map((name) => (
                  <option key={name}>{name}</option>
                ))}
              </select>
            </label>
          </div>
          <div className="dialog-actions">
            <button type="button" onClick={() => dialog.current?.close()}>Cancel</button>
            <button type="submit" className="primary" disabled={!className}>Create</button>
          </div>
        </form>
      </dialog>
    </>
  );
}
