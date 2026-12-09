// Colours of the tree view. Node power is a magnitude, so each measure gets one hue whose lightness
// carries the value: dark (close to the canvas) for little, light for much. Offence is the warm hue,
// everything else the cool one, the way PoB's own red/blue heat map reads.

export const INK = {
  /** The build's own path, where the tree is too small for its art to show it. */
  allocated: "#e6c98f",
  /** The node the panel or the pointer is on. */
  path: "#ffffff",
  search: "#b79cff",
};

type Rgb = [number, number, number];

function toLinear(channel: number): number {
  const c = channel / 255;
  return c <= 0.04045 ? c / 12.92 : ((c + 0.055) / 1.055) ** 2.4;
}

function fromLinear(value: number): number {
  const c = value <= 0.0031308 ? value * 12.92 : 1.055 * value ** (1 / 2.4) - 0.055;
  return Math.round(Math.min(1, Math.max(0, c)) * 255);
}

function hexToRgb(hex: string): Rgb {
  const n = parseInt(hex.slice(1), 16);
  return [(n >> 16) & 255, (n >> 8) & 255, n & 255];
}

function rgbToOklab([r, g, b]: Rgb): Rgb {
  const lr = toLinear(r), lg = toLinear(g), lb = toLinear(b);
  const l = Math.cbrt(0.4122214708 * lr + 0.5363325363 * lg + 0.0514459929 * lb);
  const m = Math.cbrt(0.2119034982 * lr + 0.6806995451 * lg + 0.1073969566 * lb);
  const s = Math.cbrt(0.0883024619 * lr + 0.2817188376 * lg + 0.6299787005 * lb);
  return [0.2104542553 * l + 0.793617785 * m - 0.0040720468 * s, 1.9779984951 * l - 2.428592205 * m + 0.4505937099 * s, 0.0259040371 * l + 0.7827717662 * m - 0.808675766 * s];
}

/** Null when the colour is outside what a screen can show. */
function oklabToRgb([L, a, b]: Rgb): Rgb | null {
  const l = (L + 0.3963377774 * a + 0.2158037573 * b) ** 3;
  const m = (L - 0.1055613458 * a - 0.0638541728 * b) ** 3;
  const s = (L - 0.0894841775 * a - 1.291485548 * b) ** 3;
  const rgb = [4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s, -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s, -0.0041960863 * l - 0.7034186147 * m + 1.707614701 * s];
  if (rgb.some((c) => c < -0.0005 || c > 1.0005)) return null;
  return [fromLinear(rgb[0]), fromLinear(rgb[1]), fromLinear(rgb[2])];
}

function css([r, g, b]: Rgb): string {
  return `rgb(${r}, ${g}, ${b})`;
}

const STEPS = 64;

/** A ramp through the given colours, evenly spaced, mixed in OKLab. */
function rampThrough(stops: string[]): string[] {
  const labs = stops.map((hex) => rgbToOklab(hexToRgb(hex)));
  return Array.from({ length: STEPS }, (_, index) => {
    const at = (index / (STEPS - 1)) * (labs.length - 1);
    const low = Math.min(labs.length - 2, Math.floor(at));
    const mix = at - low;
    const lab = labs[low].map((value, channel) => value + (labs[low + 1][channel] - value) * mix) as Rgb;
    return css(oklabToRgb(lab) ?? hexToRgb(stops[low]));
  });
}

/** The same lightness steps as `like`, in the hue of `hueOf`, as vivid as a screen can show them. */
function rampInHue(like: string[], hueOf: string): string[] {
  const [, a, b] = rgbToOklab(hexToRgb(hueOf));
  const hue = Math.atan2(b, a);
  return like.map((stop) => {
    const lightness = rgbToOklab(hexToRgb(stop))[0];
    let low = 0, high = 0.25, best: Rgb = [0, 0, 0];
    for (let i = 0; i < 18; i++) {
      const chroma = (low + high) / 2;
      const rgb = oklabToRgb([lightness, chroma * Math.cos(hue), chroma * Math.sin(hue)]);
      if (rgb) {
        best = rgb;
        low = chroma;
      } else {
        high = chroma;
      }
    }
    return `#${best.map((c) => c.toString(16).padStart(2, "0")).join("")}`;
  });
}

// The reference sequential ramp, steps 700 down to 100: on a dark surface the dark end means "little"
const BLUE_STOPS = ["#0e3d7e", "#0f4a96", "#1757ac", "#1b64be", "#2370cd", "#257de0", "#338ced", "#519ced", "#6aabf1", "#84b9f3", "#9dc8f7", "#b6d5f8", "#cce3fd"];
const ORANGE_STOPS = rampInHue(BLUE_STOPS, "#e76624");

export type Hue = "warm" | "cool";

const RAMPS: Record<Hue, string[]> = { cool: rampThrough(BLUE_STOPS), warm: rampThrough(ORANGE_STOPS) };

/** The colour for a share of the largest value, 0 to 1. Small gains are stretched (square root, as PoB does) so they stay visible. */
export function heat(hue: Hue, share: number): string {
  const t = Math.sqrt(Math.min(1, Math.max(0, share)));
  return RAMPS[hue][Math.round(t * (STEPS - 1))];
}

/** For the legend: the ramp as a CSS gradient, left = nothing, right = the largest value. */
export function heatGradient(hue: Hue): string {
  const ramp = RAMPS[hue];
  const stops = [0, 0.25, 0.5, 0.75, 1].map((at) => `${ramp[Math.round(at * (STEPS - 1))]} ${at * 100}%`);
  return `linear-gradient(90deg, ${stops.join(", ")})`;
}

/** A solid swatch of the ramp, for bars and legend keys. */
export function heatSwatch(hue: Hue): string {
  return RAMPS[hue][Math.round(0.62 * (STEPS - 1))];
}

/** Stats about dealing damage wear the warm hue. */
export function hueForStat(stat: string | null): Hue {
  return stat !== null && /DPS|Damage|Dot|Speed|AverageHit|Crit|Impale/i.test(stat) ? "warm" : "cool";
}
