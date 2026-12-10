// Every gem PoB knows, asked for once per build and kept while the app runs.

import { useEffect, useState } from "react";
import { api, errorText, type GemCatalog } from "../../api";

let kept: { key: string; promise: Promise<GemCatalog>; answer?: GemCatalog } | null = null;

/** `key` names the build: another key asks again. */
function load(key: string) {
  if (!kept || kept.key !== key) {
    const entry: NonNullable<typeof kept> = { key, promise: api.gemCatalog() };
    entry.promise.then(
      (answer) => {
        entry.answer = answer;
      },
      () => {
        // A failure is asked again next time
        if (kept === entry) kept = null;
      },
    );
    kept = entry;
  }
  return kept;
}

export function useCatalog(key: string): { catalog: GemCatalog | null; error: string | null } {
  const [state, setState] = useState<{ key: string; catalog: GemCatalog | null; error: string | null }>(() => {
    const entry = load(key);
    return { key, catalog: entry.answer ?? null, error: null };
  });
  useEffect(() => {
    const entry = load(key);
    if (entry.answer) {
      if (state.key !== key || state.catalog !== entry.answer) setState({ key, catalog: entry.answer, error: null });
      return;
    }
    let stop = false;
    entry.promise.then(
      (catalog) => !stop && setState({ key, catalog, error: null }),
      (error) => !stop && setState({ key, catalog: null, error: errorText(error) }),
    );
    return () => {
      stop = true;
    };
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [key]);
  return state.key === key ? { catalog: state.catalog, error: state.error } : { catalog: null, error: null };
}
