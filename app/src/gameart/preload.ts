// Pictures a pane will need a moment after it opens (a hover look, a "current" frame), loaded and decoded when the
// pane opens, so that the first time they are drawn nothing has to be fetched. A CSS rule that only applies on hover
// asks for its picture on the first hover, and the picture pops in after the pointer got there.
//
// Only what a pane names is loaded, when it opens: nothing at start, nothing while the window is idle. The images are
// kept (a handful of small ones), so that the browser doesn't drop them from its cache.

const held = new Map<string, HTMLImageElement>();

/** Loads and decodes these pictures (addresses from art.ui / art.url; null ones are skipped), once each. */
export function holdPictures(addresses: readonly (string | null | undefined)[]): void {
  for (const address of addresses) {
    if (!address || held.has(address)) continue;
    const image = new Image();
    image.decoding = "sync";
    image.src = address;
    held.set(address, image);
    // A picture that fails is tried again the next time a pane asks (the addresses change when the game is patched)
    image.decode().catch(() => {
      if (held.get(address) === image) held.delete(address);
    });
  }
}
