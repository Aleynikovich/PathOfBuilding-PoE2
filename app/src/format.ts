// Numbers as a person reads them.

const whole = new Intl.NumberFormat("en-US", { maximumFractionDigits: 0 });
const one = new Intl.NumberFormat("en-US", { minimumFractionDigits: 1, maximumFractionDigits: 1 });
const two = new Intl.NumberFormat("en-US", { minimumFractionDigits: 2, maximumFractionDigits: 2 });
const three = new Intl.NumberFormat("en-US", { minimumFractionDigits: 3, maximumFractionDigits: 3 });

/** As many decimals as the size of the number needs: 1,192 / 74.5 / 0.46 / 0.012. */
export function number(value: number): string {
  const size = Math.abs(value);
  if (size >= 1000) return whole.format(value);
  if (size >= 10) return one.format(value);
  if (size >= 0.1) return two.format(value);
  return three.format(value);
}

export function signed(value: number): string {
  return `${value < 0 ? "−" : "+"}${number(Math.abs(value))}`;
}

/** 0.032 as "+3.2%". */
export function signedPercent(fraction: number): string {
  const percent = fraction * 100;
  const size = Math.abs(percent);
  const text = size >= 10 ? one.format(size) : two.format(size);
  return `${percent < 0 ? "−" : "+"}${text}%`;
}

/** A build stat in the header: whole numbers, large ones shortened. */
export function stat(value: number): string {
  const size = Math.abs(value);
  if (size >= 1e6) return `${two.format(value / 1e6)}M`;
  if (size >= 1e5) return `${whole.format(value / 1e3)}k`;
  return whole.format(value);
}

export function seconds(ms: number): string {
  return `${two.format(ms / 1000)} s`;
}

export function ago(modified: number, now: number): string {
  if (!modified) return "";
  const minutes = Math.max(0, (now - modified) / 60000);
  if (minutes < 1) return "now";
  if (minutes < 60) return `${Math.floor(minutes)} min ago`;
  if (minutes < 60 * 24) return `${Math.floor(minutes / 60)} h ago`;
  const days = Math.floor(minutes / (60 * 24));
  if (days < 60) return `${days} d ago`;
  return new Date(modified).toLocaleDateString("en-GB", { year: "numeric", month: "short", day: "numeric" });
}
