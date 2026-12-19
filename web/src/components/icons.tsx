import type { SVGProps } from "react";

type P = SVGProps<SVGSVGElement>;

const base = {
  fill: "none",
  stroke: "currentColor",
  strokeWidth: 1.6,
  strokeLinecap: "round" as const,
  strokeLinejoin: "round" as const,
  viewBox: "0 0 48 48",
};

export function GlassesIcon(p: P) {
  return (
    <svg {...base} aria-hidden {...p}>
      <path d="M6 20h14v5a6 6 0 0 1-12 0v-5Zm22 0h14v5a6 6 0 0 1-12 0v-5Z" />
      <path d="M20 22c1.5-1.5 6.5-1.5 8 0M6 20l2-5M42 20l-2-5" />
    </svg>
  );
}

export function PhoneIcon(p: P) {
  return (
    <svg {...base} aria-hidden {...p}>
      <rect x="15" y="5" width="18" height="38" rx="4" />
      <path d="M21 9h6" />
    </svg>
  );
}

export function LaptopIcon(p: P) {
  return (
    <svg {...base} aria-hidden {...p}>
      <rect x="10" y="9" width="28" height="20" rx="2" />
      <path d="M5 34h38l-2 4H7l-2-4Z" />
    </svg>
  );
}

export function TerminalIcon(p: P) {
  return (
    <svg {...base} aria-hidden {...p}>
      <rect x="6" y="9" width="36" height="30" rx="3" />
      <path d="M13 18l5 5-5 5M22 29h12" />
    </svg>
  );
}

export function CopyIcon(p: P) {
  return (
    <svg {...base} viewBox="0 0 24 24" aria-hidden {...p}>
      <rect x="9" y="9" width="11" height="11" rx="2" />
      <path d="M5 15V6a2 2 0 0 1 2-2h9" />
    </svg>
  );
}

export function CheckIcon(p: P) {
  return (
    <svg {...base} viewBox="0 0 24 24" aria-hidden {...p}>
      <path d="M5 12.5l4.5 4.5L19 7.5" />
    </svg>
  );
}

export function PlayIcon(p: P) {
  return (
    <svg viewBox="0 0 24 24" fill="currentColor" aria-hidden {...p}>
      <path d="M8 5.5v13a1 1 0 0 0 1.5.86l10.5-6.5a1 1 0 0 0 0-1.72L9.5 4.64A1 1 0 0 0 8 5.5Z" />
    </svg>
  );
}

export function PauseIcon(p: P) {
  return (
    <svg viewBox="0 0 24 24" fill="currentColor" aria-hidden {...p}>
      <rect x="6.5" y="5" width="4" height="14" rx="1.2" />
      <rect x="13.5" y="5" width="4" height="14" rx="1.2" />
    </svg>
  );
}

export function ReplayIcon(p: P) {
  return (
    <svg {...base} viewBox="0 0 24 24" aria-hidden {...p}>
      <path d="M4 12a8 8 0 1 0 2.6-5.9" />
      <path d="M4 4v4.5h4.5" />
    </svg>
  );
}

export function GithubIcon(p: P) {
  return (
    <svg viewBox="0 0 24 24" fill="currentColor" aria-hidden {...p}>
      <path d="M12 2a10 10 0 0 0-3.16 19.49c.5.09.68-.22.68-.48v-1.7c-2.78.6-3.37-1.34-3.37-1.34-.45-1.16-1.11-1.47-1.11-1.47-.91-.62.07-.6.07-.6 1 .07 1.53 1.03 1.53 1.03.9 1.53 2.34 1.09 2.91.83.09-.65.35-1.09.63-1.34-2.22-.25-4.56-1.11-4.56-4.95 0-1.09.39-1.99 1.03-2.69-.1-.25-.45-1.27.1-2.65 0 0 .84-.27 2.75 1.03a9.5 9.5 0 0 1 5 0c1.91-1.3 2.75-1.03 2.75-1.03.55 1.38.2 2.4.1 2.65.64.7 1.03 1.6 1.03 2.69 0 3.85-2.34 4.7-4.57 4.95.36.31.68.92.68 1.85v2.74c0 .27.18.58.69.48A10 10 0 0 0 12 2Z" />
    </svg>
  );
}
