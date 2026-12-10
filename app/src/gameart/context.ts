// What a pane gets from useGameArt(). How to use it: the comment at the top of GameArtProvider.tsx.

import { createContext, useContext } from "react";
import type { GameArt, GemTab } from "../api";

/** "asking" until the first answer; "noart" without an install (and while asking, the windows look as without). */
export type ArtState = "asking" | "art" | "noart";

export interface ItemArt {
  /** An art path, for art.url() or <GameImg path>. */
  path: string;
  /** Its size in inventory cells; undefined when its base isn't known. */
  w?: number;
  h?: number;
}

export interface GameArtValue {
  /** The answer, its maps never missing; null while asking, when asking failed (see `reason`) or in forced no-art mode. */
  art: GameArt | null;
  state: ArtState;
  /** Why there are no pictures, or why the maps are empty although pictures load. */
  reason: string | null;
  /** The address of a picture by its art path ("Art/2DItems/Rings/Basetypes/AmethystRing.dds"); null without art. */
  url(path: string | null | undefined): string | null;
  /** The address of an interface picture by its logical game name ("Art/2DArt/UIImages/InGame/Separator"); null without art. */
  ui(name: string | null | undefined): string | null;
  /** An item's picture: the unique's own if it has one, else its base's. */
  item(baseId: string | null | undefined, unique?: string | null): ItemArt | null;
  /** A socketed rune's or soul core's picture (an art path), by its name. */
  rune(name: string | null | undefined): string | null;
  /** A gem as an item, the cut stone (an art path), by its `gameId`. */
  gem(gameId: string | null | undefined): string | null;
  /** A support gem's round icon, as in a support socket (an art path), by its `gameId`. */
  support(gameId: string | null | undefined): string | null;
  /** The tabs of the game's Gemcutting window, in its order; empty without the maps. */
  tabs: GemTab[];
  /** The tabs a gem is on, by its `gameId`. */
  tabsOf(gameId: string | null | undefined): GemTab[];
  /** Asks for the addresses again and takes the answer only when it differs (the game was patched while the app
   *  runs). At most one question at a time and one every few seconds: many failing pictures can all call it. */
  refresh(): void;
}

export const NO_GAME_ART: GameArtValue = {
  art: null,
  state: "asking",
  reason: null,
  url: () => null,
  ui: () => null,
  item: () => null,
  rune: () => null,
  gem: () => null,
  support: () => null,
  tabs: [],
  tabsOf: () => [],
  refresh: () => undefined,
};

export const GameArtContext = createContext<GameArtValue>(NO_GAME_ART);

/** The game's pictures, in any pane of any window. */
export function useGameArt(): GameArtValue {
  return useContext(GameArtContext);
}
