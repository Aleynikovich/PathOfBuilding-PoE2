/**
 * The game's own pictures and fonts, for every pane in every window (the main one and the pop-outs).
 * Nothing of the game is in the repository: every picture and font comes from the player's install at run time.
 *
 * HOW TO USE (in a pane)
 *
 *   import { useGameArt, GameImg, cssUrl, uiArtPath } from "../gameart";
 *   const art = useGameArt();
 *
 * A picture is found by its art path; art.url(path) is its address (null without art). The path of:
 * - an item:           art.item(item.baseId, item.title)  -> { path, w, h } or null: the unique's own picture if it has
 *                      one, else its base's; w x h its size in inventory cells (undefined when the base is unknown)
 * - a rune, soul core: art.rune(name)                     -> path or null
 * - a gem as an item:  art.gem(gem.gameId)                -> path or null (the cut stone; supports and actives)
 * - a support's icon:  art.support(gem.gameId)            -> path or null (the round icon of a support socket)
 * - a skill icon:      gem.icon                           (a path already)
 * - a Gemcutting tab:  art.tabs (in the window's order), art.tabsOf(gem.gameId); a tab's pictures are interface
 *                      pictures: uiArtPath(tab.icon), uiArtPath(tab.background)
 * - any interface picture by its game name ("Art/2DArt/UIImages/InGame/Separator"): uiArtPath(name), or its
 *                      address at once with art.ui(name). The ones look/*.css uses are CSS variables already,
 *                      `var(--ui-plaque)`: the list is UI_PICTURES in ./pictures.ts.
 *
 * Draw a picture with <GameImg path={...} fallback={<span>{name}</span>} className="item" />: loaded at once, not draggable,
 * the fallback without art or when the picture fails, and after a failure it asks for new addresses (they change
 * when the game is patched while the app runs). A picture in CSS goes through a variable set on the element, e.g.
 * style={{ "--icon": cssUrl(art.url(gem.icon)) } as CSSProperties}; always set it (cssUrl gives `none` for null),
 * an unset variable makes the whole `background` invalid.
 *
 * NO-ART MODE (no install; also while the first answer hasn't come): every window's <html> has the class `noart` and
 * every --ui-* is `none`. The look files (src/look/*.css) have a `.noart` rule for each piece that looks different
 * then, so a pane needs no logic for it: keep the same markup in both modes, and give each picture its text (GameImg's
 * `fallback`, or an element the CSS shows only under `.noart`, as `.gem-text` in a support socket). art.state says
 * which mode it is ("asking", "art", "noart"), art.reason why there are no pictures.
 *
 * Developing (dev builds only, in the DevTools console): window.pobNoArt(true) switches every window to no-art mode
 * and keeps it across reloads (localStorage "pob.noArt"), window.pobNoArt(false) switches back; window.pobGameArt is
 * what useGameArt() gives.
 */

import { useCallback, useEffect, useMemo, useRef, useState, type ReactNode } from "react";
import { api, artUrl, errorText, uiArtPath, type GameArt } from "../api";
import { GameArtContext, NO_GAME_ART, type GameArtValue } from "./context";
import { artStyleText, STYLE_ID, STYLE_MARKER } from "./pictures";

/** How long to wait before asking again while the engines start, and at least between two refreshes. */
const RETRY_MS = 750;
const REFRESH_MS = 3000;
/** After a first answer that failed for another reason: ask again, each wait twice the last, up to this, this often. */
const FAILED_MAX_MS = 30000;
const FAILED_TRIES = 8;
const NO_ART_KEY = "pob.noArt";

/** Fills in what an older Rust side doesn't send yet. */
function complete(answer: GameArt): GameArt {
  return { ...answer, bases: answer.bases ?? {}, uniques: answer.uniques ?? {}, runes: answer.runes ?? {}, tabs: answer.tabs ?? [], gemTabs: answer.gemTabs ?? {}, supports: answer.supports ?? {} };
}

/** The answer to keep: the one there is when the addresses are the same, so that nothing draws again. */
function newer(current: GameArt | null, got: GameArt): GameArt {
  return current && current.available === got.available && current.key === got.key ? current : complete(got);
}

/** Puts the art style into a window's <head> and the no-art class on its <html>. */
function dress(doc: Document, text: string, noArt: boolean) {
  let style = doc.getElementById(STYLE_ID) as HTMLStyleElement | null;
  if (!style) {
    // A pop-out got a copy of the main window's art style when it opened, a <style> per rule: it would go stale
    for (const copy of Array.from(doc.head.querySelectorAll("style"))) {
      const css = copy.textContent ?? "";
      if (css.includes(STYLE_MARKER) || (css.startsWith("@font-face") && css.includes("Fontin"))) copy.remove();
    }
    style = doc.createElement("style");
    style.id = STYLE_ID;
    doc.head.appendChild(style);
  }
  if (style.textContent !== text) style.textContent = text;
  doc.documentElement.classList.toggle("noart", noArt);
}

function undress(doc: Document) {
  doc.getElementById(STYLE_ID)?.remove();
  doc.documentElement.classList.remove("noart");
}

/** `windows`: the main window and the pop-outs, as App has them; each gets the fonts, the pictures and the class. */
export function GameArtProvider({ windows, children }: { windows: readonly Window[]; children: ReactNode }) {
  const [answer, setAnswer] = useState<GameArt | null>(null);
  const [failure, setFailure] = useState<string | null>(null);
  const [forcedNoArt, setForcedNoArt] = useState(() => import.meta.env.DEV && localStorage.getItem(NO_ART_KEY) === "1");

  // Until the engines are up the answer is "the engines are still starting": ask again until it isn't. Any other
  // failure leaves the windows without pictures for now and asks again, less and less often: in no-art mode no
  // picture fails, so nothing else would ever ask
  useEffect(() => {
    let stop = false;
    let timer: ReturnType<typeof setTimeout> | undefined;
    let failed = 0;
    const ask = () => {
      api.gameArt().then(
        (got) => {
          if (stop) return;
          setAnswer((current) => newer(current, got));
          setFailure(null);
        },
        (error) => {
          if (stop) return;
          const text = errorText(error);
          if (/still starting/i.test(text)) {
            timer = setTimeout(ask, RETRY_MS);
            return;
          }
          setFailure(text);
          failed += 1;
          if (failed < FAILED_TRIES) timer = setTimeout(ask, Math.min(RETRY_MS * 2 ** failed, FAILED_MAX_MS));
        },
      );
    };
    ask();
    return () => {
      stop = true;
      clearTimeout(timer);
    };
  }, []);

  const asking = useRef(false);
  const asked = useRef(0);
  /** A refresh asked for too soon after the last, waiting for its turn. */
  const queued = useRef<ReturnType<typeof setTimeout> | undefined>(undefined);
  const refresh = useCallback(() => {
    if (queued.current !== undefined) return;
    // One at a time, and at most one per REFRESH_MS. One asked for sooner runs when its turn comes rather than being
    // dropped: a picture that fails while the game's files are being patched may come just after a refresh that
    // still got the old addresses
    const wait = asking.current ? REFRESH_MS : asked.current + REFRESH_MS - Date.now();
    if (wait > 0) {
      queued.current = setTimeout(() => {
        queued.current = undefined;
        refresh();
      }, wait);
      return;
    }
    asking.current = true;
    asked.current = Date.now();
    api
      .gameArt()
      .then(
        (got) => {
          setAnswer((current) => newer(current, got));
          setFailure(null);
        },
        () => undefined,
      )
      .finally(() => {
        asking.current = false;
      });
  }, []);
  useEffect(() => () => clearTimeout(queued.current), []);

  useEffect(() => {
    if (!import.meta.env.DEV) return;
    const hook = window as unknown as { pobNoArt?: (on: boolean) => void };
    hook.pobNoArt = (on) => {
      if (on) localStorage.setItem(NO_ART_KEY, "1");
      else localStorage.removeItem(NO_ART_KEY);
      setForcedNoArt(on);
    };
    return () => {
      delete hook.pobNoArt;
    };
  }, []);

  const value = useMemo<GameArtValue>(() => {
    if (forcedNoArt) return { ...NO_GAME_ART, state: "noart", reason: "No-art mode is on for developing (window.pobNoArt)", refresh };
    if (!answer) return { ...NO_GAME_ART, state: failure ? "noart" : "asking", reason: failure, refresh };
    const art = answer;
    const on = art.available && !!art.key;
    const url = (path: string | null | undefined) => (on && path ? artUrl(art, path) : null);
    const baseOf = (id: string | null | undefined) => (id ? art.bases[id] : undefined);
    return {
      art,
      state: on ? "art" : "noart",
      reason: art.reason ?? null,
      url,
      ui: (name) => (name ? url(uiArtPath(name)) : null),
      item: (baseId, unique) => {
        const base = baseOf(baseId);
        const path = (unique ? art.uniques[unique]?.[0] : undefined) ?? base?.[2];
        return path ? { path, w: base?.[0], h: base?.[1] } : null;
      },
      rune: (name) => (name ? baseOf(art.runes[name])?.[2] ?? null : null),
      gem: (gameId) => baseOf(gameId)?.[2] ?? null,
      support: (gameId) => (gameId ? art.supports[gameId] ?? null : null),
      tabs: art.tabs,
      tabsOf: (gameId) => (gameId ? (art.gemTabs[gameId] ?? []).map((index) => art.tabs[index]).filter(Boolean) : []),
      refresh,
    };
  }, [answer, failure, forcedNoArt, refresh]);

  // Every window: the fonts and the pictures in one <style>, and `noart` on <html> while there are no pictures
  const noArt = value.state !== "art";
  const styleText = useMemo(() => artStyleText(noArt ? null : value.url, uiArtPath), [noArt, value]);
  const dressed = useRef<readonly Window[]>([]);
  useEffect(() => {
    dressed.current = windows;
    for (const each of windows) {
      try {
        dress(each.document, styleText, noArt);
      } catch {
        // A pop-out that is closing has no document left
      }
    }
  }, [windows, styleText, noArt]);
  useEffect(
    () => () => {
      for (const each of dressed.current) {
        try {
          undress(each.document);
        } catch {
          // closed
        }
      }
    },
    [],
  );

  if (import.meta.env.DEV) (window as unknown as { pobGameArt: GameArtValue }).pobGameArt = value;

  return <GameArtContext.Provider value={value}>{children}</GameArtContext.Provider>;
}
