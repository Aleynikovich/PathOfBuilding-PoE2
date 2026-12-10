// One of the game's pictures as an <img>, by its art path. See the comment at the top of GameArtProvider.tsx.

import { useState, type ImgHTMLAttributes, type ReactNode, type SyntheticEvent } from "react";
import { useGameArt } from "./context";

export interface GameImgProps extends Omit<ImgHTMLAttributes<HTMLImageElement>, "src"> {
  /** The picture's art path (art.item(...).path, art.gem(...), gem.icon, uiArtPath(name)...); null for none. */
  path: string | null | undefined;
  /** What shows instead without art, without a path, or when the picture fails to load: text, or nothing. */
  fallback?: ReactNode;
}

/** Lazy and not draggable. A picture that fails shows the fallback and asks for new addresses (the game may have
 *  been patched); when they come, it tries again. */
export function GameImg({ path, fallback = null, alt = "", onError, ...rest }: GameImgProps) {
  const art = useGameArt();
  const src = art.url(path);
  /** The address that failed: a new one (after a patch) is tried again. */
  const [failed, setFailed] = useState<string | null>(null);
  if (!src || failed === src) return <>{fallback}</>;
  const fail = (event: SyntheticEvent<HTMLImageElement, Event>) => {
    setFailed(src);
    art.refresh();
    onError?.(event);
  };
  return <img {...rest} src={src} alt={alt} loading="lazy" decoding="async" draggable={false} onError={fail} />;
}
