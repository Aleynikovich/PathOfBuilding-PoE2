// How a node's power is put into words, in the list and in the tooltip alike.

import type { PowerRow } from "../api";
import * as format from "../format";
import type { Ranking } from "../tree/model";

/** The value a node is ranked by, as text. */
export function scoreText(ranking: Ranking, score: number): string {
  const perPoint = ranking.metric === "perPoint" ? " / pt" : "";
  // The offence of the combined view is a share of current DPS
  if (ranking.stat === null && ranking.side === "offence") return `${format.signedPercent(score)}${perPoint}`;
  return `${format.signed(score)}${perPoint}`;
}

/** Everything PoB worked out for one node, as label and value. `points` is how far away the node is. */
export function figures(row: PowerRow, ranking: Ranking, points: number): [label: string, value: string][] {
  const out: [string, string][] = [];
  if (ranking.stat === null) {
    if (row.offence !== undefined) out.push(["DPS", format.signedPercent(row.offence)]);
    if (row.defence !== undefined) out.push(["Defence score", format.signed(row.defence)]);
    return out;
  }
  if (row.singleStat !== undefined) out.push(["Node alone", format.signed(row.singleStat)]);
  if (row.pathPower !== undefined && points > 1) {
    out.push(["Whole path", format.signed(row.pathPower)]);
    out.push(["Per point", format.signed(row.pathPower / points)]);
  }
  return out;
}
