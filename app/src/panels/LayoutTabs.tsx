import { useEffect, useRef, useState, useSyncExternalStore } from "react";
import { addLayout, canDelete, deleteLayout, duplicateLayout, renameLayout, resetLayout, select, snapshot, subscribe, type LayoutEntry } from "./layouts";

/** A tab for each layout, in the top bar: a click switches the window to it. A tab's menu (right click, or the dots on the tab in use) changes it. */
export function LayoutTabs() {
  const { layouts, active } = useSyncExternalStore(subscribe, snapshot);
  /** The layout whose menu is open, and whether it is asking to be deleted. */
  const [menu, setMenu] = useState<{ id: string; deleting: boolean } | null>(null);
  const [renaming, setRenaming] = useState<string | null>(null);
  return (
    <nav className="layout-tabs" aria-label="Layouts">
      {layouts.map((entry) => (
        <Tab
          key={entry.id}
          entry={entry}
          on={entry.id === active}
          menu={menu?.id === entry.id ? menu : null}
          renaming={renaming === entry.id}
          onMenu={(open) => setMenu(open ? { id: entry.id, deleting: false } : null)}
          onAskDelete={() => setMenu({ id: entry.id, deleting: true })}
          onRename={(name) => {
            if (name !== null) renameLayout(entry.id, name);
            setRenaming(null);
          }}
          onStartRename={() => {
            setMenu(null);
            setRenaming(entry.id);
          }}
        />
      ))}
      <button className="layout-add" title="New layout, copied from this one" aria-label="New layout" onClick={() => addLayout()}>+</button>
    </nav>
  );
}

interface TabProps {
  entry: LayoutEntry;
  on: boolean;
  menu: { deleting: boolean } | null;
  renaming: boolean;
  onMenu(open: boolean): void;
  onAskDelete(): void;
  onRename(name: string | null): void;
  onStartRename(): void;
}

function Tab({ entry, on, menu, renaming, onMenu, onAskDelete, onRename, onStartRename }: TabProps) {
  const input = useRef<HTMLInputElement>(null);
  /** The name was settled by a key: the box losing focus as it goes is not another answer. */
  const settled = useRef(false);
  const finish = (name: string | null) => {
    if (settled.current) return;
    settled.current = true;
    onRename(name);
  };
  useEffect(() => {
    if (renaming) {
      settled.current = false;
      input.current?.select();
    }
  }, [renaming]);
  const close = () => onMenu(false);
  const may = canDelete();
  return (
    <div className={on ? "layout-tab on" : "layout-tab"} onContextMenu={(event) => (event.preventDefault(), onMenu(true))}>
      {renaming ? (
        <input
          ref={input}
          className="layout-name"
          defaultValue={entry.name}
          maxLength={40}
          autoFocus
          aria-label="Layout name"
          onBlur={(event) => finish(event.currentTarget.value)}
          onKeyDown={(event) => {
            if (event.key === "Enter") finish(event.currentTarget.value);
            else if (event.key === "Escape") finish(null);
          }}
        />
      ) : (
        <button className="layout-label" aria-pressed={on} title={entry.name} onClick={() => select(entry.id)} onDoubleClick={onStartRename}>
          {entry.name}
        </button>
      )}
      {on && !renaming && (
        <button className="layout-more" title="Rename, copy, reset or delete this layout" aria-label="Layout menu" aria-expanded={menu !== null} onClick={() => onMenu(menu === null)}>
          ⋯
        </button>
      )}
      {menu && (
        <>
          <div className="scrim" onClick={close} />
          <div className="menu-pop layout-menu" role="menu">
            {menu.deleting ? (
              <>
                <div className="menu-ask">Delete {entry.name}? It comes with the app; reset it instead to keep it.</div>
                <button
                  role="menuitem"
                  onClick={() => {
                    close();
                    deleteLayout(entry.id);
                  }}
                >
                  Delete
                </button>
                <button role="menuitem" onClick={close}>Keep it</button>
              </>
            ) : (
              <>
                <button role="menuitem" onClick={onStartRename}>Rename</button>
                <button
                  role="menuitem"
                  onClick={() => {
                    close();
                    duplicateLayout(entry.id);
                  }}
                >
                  Duplicate
                </button>
                <button
                  role="menuitem"
                  title="Back to the arrangement it came with"
                  onClick={() => {
                    close();
                    resetLayout(entry.id);
                  }}
                >
                  Reset
                </button>
                <hr />
                <button
                  role="menuitem"
                  disabled={!may}
                  title={may ? undefined : "The last layout stays"}
                  onClick={() => {
                    if (entry.bundled) onAskDelete();
                    else {
                      close();
                      deleteLayout(entry.id);
                    }
                  }}
                >
                  Delete
                </button>
              </>
            )}
          </div>
        </>
      )}
    </div>
  );
}
