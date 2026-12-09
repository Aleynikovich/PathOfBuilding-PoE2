import type { NodeType } from "../api";

/** The shape the tree draws a kind of node with, as a small mark beside text. */
export function NodeShape({ type }: { type: NodeType }) {
  return <span className={`shape shape-${type}`} aria-hidden="true" />;
}
