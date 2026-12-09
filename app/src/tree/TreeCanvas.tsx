import { forwardRef, useEffect, useImperativeHandle, useRef } from "react";
import { api } from "../api";
import type { Ranking, TreeModel, TreeView } from "./model";
import { TreeRenderer, type Anchor, type Marks } from "./renderer";

export interface TreeCanvasHandle {
  fit(ids?: Iterable<number>, animate?: boolean): void;
  centerOn(id: number): void;
  zoomBy(factor: number): void;
  /** To be called when the tree's pane may have gone to another window. */
  rehome(): void;
}

interface Props {
  model: TreeModel | null;
  view: TreeView | null;
  ranking: Ranking | null;
  marks: Marks;
  /** When this changes (another build was opened), the view moves to show `fitIds`. */
  fitKey: number;
  fitIds: number[];
  onHover(anchor: Anchor | null): void;
  onClick(id: number): void;
  /** Artwork that couldn't be loaded or drawn. */
  onProblem(text: string): void;
}

/** The two canvases the tree is drawn on: PoB's artwork, and the fork's marks over it. All drawing and pointer handling is in renderer.ts. */
export const TreeCanvas = forwardRef<TreeCanvasHandle, Props>(function TreeCanvas({ model, view, ranking, marks, fitKey, fitIds, onHover, onClick, onProblem }, ref) {
  const picture = useRef<HTMLCanvasElement>(null);
  const overlay = useRef<HTMLCanvasElement>(null);
  const renderer = useRef<TreeRenderer | null>(null);
  // The renderer lives as long as the canvases; it always calls the newest handlers
  const handlers = useRef({ onHover, onClick, onProblem });
  handlers.current = { onHover, onClick, onProblem };

  useEffect(() => {
    const loadArt = (key: string) => {
      const slash = key.indexOf("/");
      return api.treeArt(key.slice(0, slash), key.slice(slash + 1));
    };
    const created = new TreeRenderer(picture.current!, overlay.current!, loadArt, {
      onHover: (anchor) => handlers.current.onHover(anchor),
      onClick: (id) => handlers.current.onClick(id),
      onProblem: (text) => handlers.current.onProblem(text),
    });
    renderer.current = created;
    // For poking at the tree from the developer tools while working on it, and for counting how often it is made
    if (import.meta.env.DEV) {
      const dev = window as unknown as { tree: TreeRenderer; treesMade?: number };
      dev.tree = created;
      dev.treesMade = (dev.treesMade ?? 0) + 1;
    }
    return () => {
      created.destroy();
      renderer.current = null;
    };
  }, []);

  useEffect(() => renderer.current?.setTree(model, view), [model, view]);
  // After the tree is set, and not from the parent: this must also run for a renderer made anew
  const firstView = useRef(fitIds);
  firstView.current = fitIds;
  useEffect(() => renderer.current?.fit(firstView.current), [fitKey]);
  useEffect(() => renderer.current?.setRanking(ranking), [ranking]);
  useEffect(() => renderer.current?.setMarks(marks), [marks]);

  useImperativeHandle(ref, () => ({
    fit: (ids, animate) => renderer.current?.fit(ids, animate),
    centerOn: (id) => renderer.current?.centerOn(id),
    zoomBy: (factor) => renderer.current?.zoomBy(factor),
    rehome: () => renderer.current?.rehome(),
  }), []);

  return (
    <>
      <canvas ref={picture} className="tree-canvas" />
      <canvas ref={overlay} className="tree-canvas tree-marks" />
    </>
  );
});
