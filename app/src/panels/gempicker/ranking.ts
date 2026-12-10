// Asking the engines to rank the gems for a socket: one request per change of what is asked (socket, kind, stat,
// level, measure, the build's revision), never one per cell. A ranking that a newer one overtook answers null and is
// dropped.

import { useEffect, useState } from "react";
import { api, errorText, type GemPower, type GemRankOptions } from "../../api";

let ticket = 0;

export interface RankRequest {
  /** Names the request: a new key asks again. */
  key: string;
  group: number | "new";
  slot: number;
  options: GemRankOptions;
  /** Also ask for every gem in a new group of its own (for the main skill's socket: buffs and curses do no damage
   *  in its place, but help as a group of their own). */
  own: GemRankOptions | null;
}

export interface Ranked {
  key: string;
  power: GemPower;
}

/** A newer request of someone else's can overtake ours too: then ours is asked again, a few times. */
const RETRIES = 3;

async function ask(group: number | "new", slot: number, options: GemRankOptions, stopped: () => boolean): Promise<GemPower | null> {
  for (let attempt = 0; attempt <= RETRIES && !stopped(); attempt++) {
    const answer = await api.gemPower(group, slot, options, ++ticket);
    if (answer || stopped()) return answer;
  }
  return null;
}

export function useRanking(request: RankRequest | null): { ranking: Ranked | null; own: Ranked | null; working: boolean; error: string | null } {
  const [ranking, setRanking] = useState<Ranked | null>(null);
  const [own, setOwn] = useState<Ranked | null>(null);
  const [working, setWorking] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const key = request?.key ?? null;

  useEffect(() => {
    if (!request) return;
    let stop = false;
    const stopped = () => stop;
    setWorking(true);
    setError(null);
    (async () => {
      try {
        const power = await ask(request.group, request.slot, request.options, stopped);
        if (stop || !power) return;
        setRanking({ key: request.key, power });
        if (request.own) {
          const alone = await ask("new", 1, request.own, stopped);
          if (stop) return;
          if (alone) setOwn({ key: request.key, power: alone });
        }
      } catch (failure) {
        if (!stop) setError(errorText(failure));
      } finally {
        if (!stop) setWorking(false);
      }
    })();
    return () => {
      stop = true;
    };
    // The request is named by its key
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [key]);

  return { ranking, own: own && own.key === ranking?.key ? own : null, working, error };
}
