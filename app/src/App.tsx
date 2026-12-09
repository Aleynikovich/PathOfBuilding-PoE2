import { open as pickFile, save as pickSavePath } from "@tauri-apps/plugin-dialog";
import { useCallback, useEffect, useMemo, useRef, useState } from "react";
import { api, errorText, type Attribute, type BuildList as Builds, type Edited, type EditOp, type EngineStatus, type NodePreview, type Opened, type Power, type PowerStat, type Sheet, type Summary, type TreeState } from "./api";
import { BuildList } from "./panels/BuildList";
import { CalcsView } from "./panels/CalcsView";
import { ConfigView } from "./panels/ConfigView";
import { GearPane } from "./panels/GearPane";
import { PowerPanel, type PowerPrefs } from "./panels/PowerPanel";
import { Sidebar } from "./panels/Sidebar";
import { SkillsView } from "./panels/SkillsView";
import { TopBar } from "./panels/TopBar";
import { Legend, NodeTooltip, TreeToolbar } from "./panels/TreeOverlays";
import { PANES, type PaneId } from "./panels/layout";
import { Workspace, type WorkspaceHandle } from "./panels/Workspace";
import { buildModel, buildView, pathTo, rank, searchNodes, type TreeModel } from "./tree/model";
import type { Anchor, Marks } from "./tree/renderer";
import { TreeCanvas, type TreeCanvasHandle } from "./tree/TreeCanvas";
import { isTyping, withoutBrowserMenu } from "./windows";

interface Build {
  /** Changes with every build opened, also when the same file is opened again. */
  key: number;
  name: string;
  path: string | null;
  model: TreeModel;
  powerStats: PowerStat[];
  baseline: Summary;
}

const DEFAULT_PREFS: PowerPrefs = { stat: null, metric: "perPoint", side: "offence", maxDepth: null, kinds: { Normal: true, Notable: true, Keystone: true, Ascendancy: true } };
const PREFS_KEY = "pob.power";
const LAST_BUILD_KEY = "pob.lastBuild";
/** How many of the best nodes carry a numbered label on the tree. */
const LABELLED = 5;

function loadPrefs(): PowerPrefs {
  try {
    const saved = JSON.parse(localStorage.getItem(PREFS_KEY) ?? "{}");
    return { ...DEFAULT_PREFS, ...saved, kinds: { ...DEFAULT_PREFS.kinds, ...saved.kinds } };
  } catch {
    return DEFAULT_PREFS;
  }
}

export function App() {
  const [status, setStatus] = useState<EngineStatus>({ state: "starting", engines: 0, pinned: false, bootMs: 0, error: null, pobRoot: null, pobVersion: null });
  const [builds, setBuilds] = useState<Builds | null>(null);
  const [build, setBuild] = useState<Build | null>(null);
  const [summary, setSummary] = useState<Summary | null>(null);
  const [treeState, setTreeState] = useState<TreeState | null>(null);
  const [sheet, setSheet] = useState<Sheet | null>(null);
  const [buildsOpen, setBuildsOpen] = useState(false);
  /** Counts the edits of the open build; node power is worked out again for each. */
  const [revision, setRevision] = useState(0);
  const [loading, setLoading] = useState(false);
  const [editing, setEditing] = useState(false);
  const [notice, setNotice] = useState<string | null>(null);
  /** Good news, such as where a build was saved. */
  const [done, setDone] = useState<string | null>(null);

  const [prefs, setPrefs] = useState<PowerPrefs>(loadPrefs);
  const [power, setPower] = useState<Power | null>(null);
  const [powerBusy, setPowerBusy] = useState(false);
  const [powerError, setPowerError] = useState<string | null>(null);

  const [attribute, setAttribute] = useState<Attribute>("Str");
  const [search, setSearch] = useState("");
  const [hover, setHover] = useState<Anchor | null>(null);
  const [listHover, setListHover] = useState<number | null>(null);
  const [focus, setFocus] = useState<number | null>(null);

  const canvas = useRef<TreeCanvasHandle>(null);
  const stage = useRef<HTMLDivElement>(null);
  const searchBox = useRef<HTMLInputElement>(null);
  const workspace = useRef<WorkspaceHandle>(null);
  const buildKey = useRef(0);
  const ticket = useRef(0);

  /** The panes that are in the workspace, in front or behind a tab; the others were closed. */
  const [openPanes, setOpenPanes] = useState<ReadonlySet<PaneId>>(() => new Set(PANES));
  /** The main window, and the windows of panes that were popped out of it. */
  const [windows, setWindows] = useState<Window[]>(() => [window]);
  const paneMoved = useCallback(() => canvas.current?.rehome(), []);

  // --- engines and the list of builds ---

  const refreshBuilds = useCallback(() => {
    api.listBuilds().then(setBuilds, (error) => setNotice(errorText(error)));
  }, []);

  useEffect(() => {
    let stop = false;
    const unlisten = api.onStatus((next) => !stop && setStatus(next));
    // The engines may have started before this window could listen
    api.status().then((next) => !stop && setStatus(next));
    return () => {
      stop = true;
      unlisten.then((off) => off());
    };
  }, []);

  const load = useCallback(async (action: () => Promise<Opened>) => {
    setLoading(true);
    setNotice(null);
    try {
      const opened = await action();
      setBuild({ key: ++buildKey.current, name: opened.name, path: opened.path, model: buildModel(opened.tree), powerStats: opened.powerStats, baseline: opened.summary });
      setSummary(opened.summary);
      setTreeState(opened.tree.state);
      setSheet(opened.sheet);
      setBuildsOpen(false);
      setAttribute(opened.tree.state.attribute);
      setRevision(0);
      setPower(null);
      setFocus(null);
      setHover(null);
      setSearch("");
      if (opened.path) localStorage.setItem(LAST_BUILD_KEY, opened.path);
    } catch (error) {
      setNotice(errorText(error));
    } finally {
      setLoading(false);
    }
  }, []);

  useEffect(() => {
    if (status.state !== "ready") return;
    api.listBuilds().then((list) => {
      setBuilds(list);
      // Carry on where the last session stopped
      const last = localStorage.getItem(LAST_BUILD_KEY);
      if (last && list.builds.some((entry) => entry.path === last)) load(() => api.openBuild(last));
    }, (error) => setNotice(errorText(error)));
  }, [status.state, load]);

  const pick = useCallback(async () => {
    const path = await pickFile({ title: "Open a Path of Building build", multiple: false, filters: [{ name: "Path of Building build", extensions: ["xml"] }] });
    if (typeof path === "string") load(() => api.openBuild(path));
  }, [load]);

  const saveAs = useCallback(async () => {
    if (!build) return;
    const folder = builds?.folders[0];
    const fileName = `${build.name.replace(/[\\/:*?"<>|]/g, " ").trim() || "Build"} (plan).xml`;
    const path = await pickSavePath({ title: "Save the build as", defaultPath: folder ? `${folder}\\${fileName}` : fileName, filters: [{ name: "Path of Building build", extensions: ["xml"] }] });
    if (!path) return;
    setNotice(null);
    try {
      setDone(`Saved to ${await api.saveBuild(path)}`);
      refreshBuilds();
    } catch (error) {
      setNotice(errorText(error));
    }
  }, [build, builds, refreshBuilds]);

  useEffect(() => {
    if (!done) return;
    const timer = setTimeout(() => setDone(null), 6000);
    return () => clearTimeout(timer);
  }, [done]);

  // --- the tree and its edits ---

  const model = build?.model ?? null;
  const view = useMemo(() => (model && treeState ? buildView(model, treeState) : null), [model, treeState]);

  /** The allocated part of the main tree. The ascendancy sits far out on the rim and would shrink the view. */
  const buildNodes = useMemo(() => {
    if (!model || !treeState) return [];
    const main = treeState.alloc.filter((id) => !model.byId.get(id)?.ascendancy);
    return main.length > 0 ? main : treeState.alloc;
  }, [model, treeState]);

  /** Changes wait for one another: the engines take one at a time. */
  const queue = useRef<Promise<unknown>>(Promise.resolve());
  const waiting = useRef(0);

  /** Sends one change to the engines and takes the build as it is afterwards. */
  const change = useCallback((action: () => Promise<Edited>): Promise<boolean> => {
    waiting.current += 1;
    setEditing(true);
    const result = queue.current.then(async () => {
      setNotice(null);
      try {
        const edited = await action();
        setSummary(edited.summary);
        setTreeState(edited.state);
        setSheet(edited.sheet);
        setRevision((count) => count + 1);
        return true;
      } catch (error) {
        setNotice(errorText(error));
        return false;
      } finally {
        waiting.current -= 1;
        if (waiting.current === 0) setEditing(false);
      }
    });
    queue.current = result;
    return result;
  }, []);

  const edit = useCallback(async (op: EditOp | "reset", id?: number) => {
    // A click on the tree while it is changing was aimed at the tree as it was
    if (editing) return;
    const done = await change(() => (op === "reset" ? api.reloadBuild() : api.editTree(op, id, op === "alloc" ? attribute : undefined)));
    if (done && (op !== "alloc" || id === focus)) setFocus(null);
  }, [change, editing, attribute, focus]);

  const setMainSkill = useCallback((index: number) => {
    change(() => api.setMainSkill(index));
  }, [change]);

  const setConfig = useCallback((name: string, value: boolean | number | "") => change(() => api.setConfig(name, value)), [change]);

  const clickNode = useCallback((id: number) => {
    const node = model?.byId.get(id);
    if (!node || !view || node.type === "ClassStart" || node.type === "AscendClassStart") return;
    if (view.alloc.has(id)) edit("dealloc", id);
    else if (view.reach.has(id)) edit("alloc", id);
    else setNotice(`${node.name} can't be reached from your tree.`);
  }, [model, view, edit]);

  // The shortcuts work in every window the build is shown in
  useEffect(() => {
    const onKey = (event: KeyboardEvent) => {
      const typing = isTyping(event.target);
      if (event.key === "Escape") {
        setBuildsOpen(false);
        setSearch("");
        setFocus(null);
        if (typing) (event.target as HTMLElement).blur();
      } else if (event.key === "/" && !typing) {
        event.preventDefault();
        // The tree may be in another window than the one the key was pressed in
        searchBox.current?.ownerDocument.defaultView?.focus();
        searchBox.current?.focus();
      } else if (event.ctrlKey && !typing && treeState) {
        const key = event.key.toLowerCase();
        if (key === "z" && !event.shiftKey && treeState.canUndo) edit("undo");
        else if ((key === "y" || (key === "z" && event.shiftKey)) && treeState.canRedo) edit("redo");
      }
    };
    for (const each of windows) each.addEventListener("keydown", onKey);
    return () => {
      for (const each of windows) each.removeEventListener("keydown", onKey);
    };
  }, [edit, treeState, windows]);

  useEffect(() => {
    // The main window has had this since main.tsx
    const popouts = windows.slice(1);
    for (const each of popouts) each.document.addEventListener("contextmenu", withoutBrowserMenu);
    return () => {
      for (const each of popouts) each.document.removeEventListener("contextmenu", withoutBrowserMenu);
    };
  }, [windows]);

  // A pop-out's title bar says what is in it
  useEffect(() => {
    for (const each of windows.slice(1)) each.document.title = build ? `${build.name} · Path of Building 2 (fork)` : "Path of Building 2 (fork)";
  }, [windows, build?.name]);

  // --- node power ---

  useEffect(() => localStorage.setItem(PREFS_KEY, JSON.stringify(prefs)), [prefs]);

  /** Node power shows on the tree and in the list of best nodes: with both closed, nobody would see it. */
  const powerWanted = openPanes.has("tree") || openPanes.has("power");
  /** The build and edit the ranking on screen is for. */
  const powerFor = useRef("");

  useEffect(() => {
    if (!build || !powerWanted) return;
    // Closing and opening a pane changes nothing about the build
    const asked = `${build.key}/${revision}/${prefs.stat}/${prefs.maxDepth}`;
    if (asked === powerFor.current) return;
    powerFor.current = asked;
    const mine = ++ticket.current;
    setPowerBusy(true);
    setPowerError(null);
    api.nodePower(prefs.stat, prefs.maxDepth, mine).then((result) => {
      // An answer that a newer request has overtaken is dropped
      if (mine !== ticket.current) return;
      if (result) setPower(result);
      setPowerBusy(false);
    }, (error) => {
      if (mine === ticket.current) {
        setPowerError(errorText(error));
        setPowerBusy(false);
      }
    });
    // Runs for a new build, an edit, another stat or another reach, and for nothing else
  }, [build?.key, revision, prefs.stat, prefs.maxDepth, powerWanted]);

  const ranking = useMemo(() => (model && view && power ? rank(model, view, power, prefs.metric, prefs.side) : null), [model, view, power, prefs.metric, prefs.side]);
  const powerById = useMemo(() => new Map(power?.nodes.map((row) => [row.id, row])), [power]);
  const placeById = useMemo(() => new Map(ranking?.rows.map((entry, index) => [entry.node.id, index + 1])), [ranking]);

  const matches = useMemo(() => (model && view && search.trim() ? searchNodes(model, view, search) : null), [model, view, search]);

  const marked = hover?.id ?? listHover ?? focus;
  const marks = useMemo<Marks>(() => {
    const path = view && marked !== null && !view.alloc.has(marked) ? new Set(pathTo(view, marked)) : new Set<number>();
    return { hover: hover?.id ?? listHover, focus, path, search: matches ?? new Set(), top: ranking?.rows.slice(0, LABELLED).map((entry) => entry.node.id) ?? [] };
  }, [view, marked, hover?.id, listHover, focus, matches, ranking]);

  const focusNode = useCallback((id: number | null) => {
    setFocus(id);
    if (id !== null) canvas.current?.centerOn(id);
  }, []);

  // --- what the hovered node would change ---

  /** What the engine has answered, for the build as it is now. */
  const previews = useRef(new Map<number, NodePreview>());
  const previewsFor = useRef(0);
  const [preview, setPreview] = useState<{ id: number; changes: NodePreview } | null>(null);

  useEffect(() => {
    previews.current.clear();
    previewsFor.current += 1;
    setPreview(null);
  }, [build?.key, revision]);

  const hoverId = hover?.id ?? null;
  useEffect(() => {
    if (hoverId === null || editing) return;
    const known = previews.current.get(hoverId);
    if (known) {
      setPreview({ id: hoverId, changes: known });
      return;
    }
    let stop = false;
    const asked = previewsFor.current;
    // Not for every node the pointer crosses on its way
    const timer = setTimeout(() => {
      api.previewNode(hoverId).then(
        (changes) => {
          if (asked === previewsFor.current) previews.current.set(hoverId, changes);
          if (!stop) setPreview({ id: hoverId, changes });
        },
        // PoB has no tooltip for some nodes, class starts among them
        () => undefined,
      );
    }, 80);
    return () => {
      stop = true;
      clearTimeout(timer);
    };
  }, [hoverId, editing, build?.key, revision]);

  const hovered = hover && model ? model.byId.get(hover.id) : undefined;
  const statLabel = build?.powerStats.find((entry) => entry.stat === prefs.stat)?.label ?? prefs.stat ?? "";
  const stageBox = stage.current?.getBoundingClientRect();

  return (
    <div className="app">
      <TopBar
        status={status}
        name={build?.name ?? null}
        summary={summary}
        state={treeState}
        editing={editing}
        buildsOpen={buildsOpen || (!build && !loading && status.state === "ready")}
        builds={
          <BuildList
            status={status}
            builds={builds}
            openPath={build?.path ?? null}
            disabled={status.state !== "ready" || loading}
            onOpen={(path) => load(() => api.openBuild(path))}
            onPickFile={pick}
            onImport={(code) => load(() => api.importCode(code))}
            onRefresh={refreshBuilds}
          />
        }
        onBuilds={setBuildsOpen}
        layout={build ? { open: openPanes, onToggle: (pane) => workspace.current?.toggle(pane), onReset: () => workspace.current?.reset() } : null}
        onUndo={() => edit("undo")}
        onRedo={() => edit("redo")}
        onReset={() => edit("reset")}
        onSave={saveAs}
      />
      {build && summary && treeState && sheet ? (
        <div className="body">
          <Workspace
            ref={workspace}
            onOpen={setOpenPanes}
            onWindows={setWindows}
            onMoved={paneMoved}
            panes={{
              stats: { body: <Sidebar summary={summary} baseline={build.baseline} skills={sheet.skills} busy={editing} onMainSkill={setMainSkill} /> },
              gear: { body: <GearPane items={sheet.items} /> },
              tree: {
                aside: (
                  <>
                    <span>Passives <strong className={treeState.points.used > treeState.points.max ? "over" : ""}>{treeState.points.used}</strong> / {treeState.points.max}</span>
                    <span>Ascendancy <strong className={treeState.points.ascendancyUsed > treeState.points.ascendancyMax ? "over" : ""}>{treeState.points.ascendancyUsed}</strong> / {treeState.points.ascendancyMax}</span>
                  </>
                ),
                body: (
                  <div className="stage" ref={stage}>
                    <TreeCanvas ref={canvas} model={model} view={view} ranking={ranking} marks={marks} fitKey={build.key} fitIds={buildNodes} onHover={setHover} onClick={clickNode} onProblem={setNotice} />
                    <TreeToolbar
                      searchBox={searchBox}
                      search={search}
                      matches={matches ? matches.size : null}
                      attribute={attribute}
                      onSearch={setSearch}
                      onAttribute={setAttribute}
                      onZoom={(factor) => canvas.current?.zoomBy(factor)}
                      onFitBuild={() => canvas.current?.fit(buildNodes, true)}
                      onFitTree={() => canvas.current?.fit(undefined, true)}
                    />
                    <Legend ranking={ranking} statLabel={statLabel} />
                    {hover && hovered && view && stageBox && (
                      <NodeTooltip
                        anchor={hover}
                        node={hovered}
                        allocated={view.alloc.has(hovered.id)}
                        points={view.reach.get(hovered.id)?.points}
                        row={powerById.get(hovered.id)}
                        ranking={ranking}
                        place={placeById.get(hovered.id)}
                        score={ranking?.rows[(placeById.get(hovered.id) ?? 0) - 1]?.score}
                        preview={preview?.id === hovered.id ? preview.changes : undefined}
                        bounds={{ width: stageBox.width, height: stageBox.height }}
                      />
                    )}
                  </div>
                ),
              },
              skills: { body: <SkillsView skills={sheet.skills} busy={editing} onMainSkill={setMainSkill} /> },
              power: {
                body: (
                  <PowerPanel
                    ranking={ranking}
                    power={power}
                    busy={powerBusy}
                    error={powerError}
                    stats={build.powerStats}
                    prefs={prefs}
                    onPrefs={(change) => setPrefs((current) => ({ ...current, ...change }))}
                    matches={matches}
                    focus={focus}
                    pointsLeft={treeState.points.max - treeState.points.used}
                    ascendancyPointsLeft={treeState.points.ascendancyMax - treeState.points.ascendancyUsed}
                    editing={editing}
                    onFocus={focusNode}
                    onHover={setListHover}
                    onAllocate={(id) => edit("alloc", id)}
                  />
                ),
              },
              calcs: { body: <CalcsView sections={sheet.calcs} /> },
              config: { body: <ConfigView sections={sheet.config} onSet={setConfig} /> },
            }}
          />
          {loading && <div className="veil"><span className="spinner" />Loading the build into every engine…</div>}
        </div>
      ) : (
        <div className="welcome">
          {status.state === "failed" ? (
            <>
              <h1>The engines didn't start</h1>
              <p className="bad">{status.error}</p>
              <p>This window needs to run from inside the Path of Building checkout it belongs to, or with <code>POB_ROOT</code> set to that folder.</p>
            </>
          ) : loading || status.state === "starting" ? (
            <p className="working"><span className="spinner" />{loading ? "Loading the build into every engine…" : "Starting Path of Building on every core…"}</p>
          ) : (
            <p>Open a build from the list, from a file, or from a build code.</p>
          )}
        </div>
      )}
      {done && !notice && (
        <div className="notice good" role="status">
          <span>{done}</span>
          <button className="ghost" onClick={() => setDone(null)} aria-label="Dismiss">✕</button>
        </div>
      )}
      {notice && (
        <div className="notice" role="alert">
          <span>{notice}</span>
          <button className="ghost" onClick={() => setNotice(null)} aria-label="Dismiss">✕</button>
        </div>
      )}
    </div>
  );
}
