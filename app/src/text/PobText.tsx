// Text as PoB writes it: colour codes inside the string, "^7" for the default colour, "^x7070FF" for any other.

import type { ReactNode } from "react";

/** PoB's numbered colours. 7 is its default text colour: here that is whatever the surrounding text has. */
const NUMBERED: Record<string, string | undefined> = {
  "0": "#000000",
  "1": "#ff5c5c",
  "2": "#5cff5c",
  "3": "#6f8cff",
  "4": "#ffff5c",
  "5": "#ff5cff",
  "6": "#5cffff",
  "7": undefined,
  "8": "#a8a8a8",
  "9": "#6b6b6b",
};

/** PoB colours that are too dark to read on this window's background, and what stands in for them. */
const READABLE: Record<string, string | undefined> = {
  // What PoB marks a change for the worse with
  dd0022: "#f2495c",
};

const CODE = /\^(x[0-9a-fA-F]{6}|[0-9])/g;

/** The text without its colour codes. */
export function plainText(text: string): string {
  return text.replace(CODE, "");
}

export function PobText({ text }: { text: string }): ReactNode {
  const parts: ReactNode[] = [];
  let colour: string | undefined;
  let from = 0;
  const push = (to: number) => {
    if (to > from) parts.push(<span key={parts.length} style={colour ? { color: colour } : undefined}>{text.slice(from, to)}</span>);
  };
  for (const match of text.matchAll(CODE)) {
    push(match.index);
    const code = match[1];
    colour = code.startsWith("x") ? READABLE[code.slice(1).toLowerCase()] ?? `#${code.slice(1)}` : NUMBERED[code];
    from = match.index + match[0].length;
  }
  push(text.length);
  return <>{parts}</>;
}
