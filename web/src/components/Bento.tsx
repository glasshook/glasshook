"use client";

import { useEffect, useState } from "react";
import { AnimatePresence, motion, useReducedMotion } from "framer-motion";
import { GlassesIcon, LaptopIcon, PhoneIcon } from "./icons";

function Card({
  title,
  children,
  id,
  className = "",
}: {
  title: string;
  children: React.ReactNode;
  id?: string;
  className?: string;
}) {
  return (
    <article id={id} className={`flex min-h-[260px] scroll-mt-24 flex-col rounded-md border border-line bg-bg p-5 ${className}`}>
      <h3 className="font-mono text-[14px] font-medium tracking-[-0.01em]">{title}</h3>
      <div className="flex flex-1 items-center justify-center pt-4">{children}</div>
    </article>
  );
}

function VoiceVision() {
  const reduce = useReducedMotion();
  const corners = [
    "left-0 top-0 border-l-2 border-t-2",
    "right-0 top-0 border-r-2 border-t-2",
    "left-0 bottom-0 border-b-2 border-l-2",
    "right-0 bottom-0 border-b-2 border-r-2",
  ];
  const heights = [10, 22, 36, 50, 30, 44, 20, 34, 14];
  return (
    <div className="relative flex h-36 w-full max-w-[240px] items-center justify-center">
      {corners.map((c, i) => (
        <motion.span
          key={c}
          className={`absolute h-6 w-6 border-accent ${c}`}
          animate={
            reduce
              ? undefined
              : { x: [0, i % 2 ? -4 : 4, 0], y: [0, i < 2 ? 4 : -4, 0], opacity: [0.7, 1, 0.7] }
          }
          transition={{ duration: 2.6, repeat: Infinity, ease: "easeInOut" }}
        />
      ))}
      <div className="flex h-14 items-center gap-[3px]" aria-hidden>
        {heights.map((h, i) => (
          <motion.span
            key={i}
            className="w-[3px] rounded-full bg-accent"
            style={{ height: h }}
            animate={reduce ? undefined : { scaleY: [0.35, 1, 0.5, 0.9, 0.35] }}
            transition={{ duration: 1.6, repeat: Infinity, delay: i * 0.08, ease: "easeInOut" }}
          />
        ))}
      </div>
    </div>
  );
}

function SwitchModels() {
  const [gpt, setGpt] = useState(false);
  const reduce = useReducedMotion();
  useEffect(() => {
    if (reduce) return;
    const id = window.setInterval(() => setGpt((v) => !v), 3200);
    return () => window.clearInterval(id);
  }, [reduce]);
  return (
    <div className="flex flex-col items-start gap-5">
      <div className="relative flex rounded-pill border border-line bg-surface p-1 font-mono text-[13px]" role="group" aria-label="Voice provider">
        <motion.span
          className="absolute inset-y-1 left-1 w-[calc(50%-4px)] rounded-pill border border-line bg-bg shadow-sm"
          animate={{ x: gpt ? "100%" : "0%" }}
          transition={{ type: "spring", stiffness: 420, damping: 32 }}
        />
        {[
          [false, "Grok Voice"],
          [true, "GPT-Live"],
        ].map(([v, l]) => (
          <button
            key={String(l)}
            type="button"
            onClick={() => setGpt(v as boolean)}
            aria-pressed={gpt === v}
            className={`relative z-10 rounded-pill px-4 py-1.5 transition-colors ${gpt === v ? "text-ink" : "text-muted"}`}
          >
            {l as string}
          </button>
        ))}
      </div>
      <div className="rounded-sm border border-line bg-surface px-3 py-1.5 font-mono text-[14px] tabular-nums">
        <AnimatePresence mode="popLayout" initial={false}>
          <motion.span
            key={gpt ? "gpt" : "grok"}
            className="inline-block"
            initial={reduce ? false : { opacity: 0, y: 8, filter: "blur(2px)" }}
            animate={{ opacity: 1, y: 0, filter: "blur(0px)" }}
            exit={reduce ? undefined : { opacity: 0, y: -8, filter: "blur(2px)" }}
            transition={{ duration: 0.28 }}
          >
            {gpt ? "165ms" : "140ms"}
          </motion.span>
        </AnimatePresence>
      </div>
    </div>
  );
}

function ProactiveMCP() {
  const reduce = useReducedMotion();
  const [phase, setPhase] = useState(reduce ? 3 : 0);
  const cmd = "POST /speak";
  useEffect(() => {
    if (reduce) return;
    const id = window.setInterval(() => setPhase((p) => (p + 1) % 6), 900);
    return () => window.clearInterval(id);
  }, [reduce]);
  const typed = Math.min(cmd.length, phase * 4 + 3);
  const ok = phase >= 2;
  const live = phase >= 3;
  const log = [
    "agent → POST /speak",
    ok ? "bridge → 200 OK" : null,
    live ? "sse → app: speak" : null,
    phase >= 4 ? "glasses: “Build finished ✓”" : null,
  ].filter(Boolean) as string[];
  return (
    <div className="flex w-full flex-col gap-3">
      <div className="rounded-sm bg-surface px-4 py-3 font-mono text-[14px] leading-6">
        <div>
          {cmd.slice(0, typed)}
          {!ok && <span className="ml-0.5 inline-block h-4 w-[2px] translate-y-[3px] bg-ink" />}
        </div>
        <div className={`transition-opacity ${ok ? "opacity-100" : "opacity-0"}`}>200 OK</div>
      </div>
      <div className="flex items-center justify-between rounded-sm border border-line px-4 py-2.5 font-mono text-[13px]">
        <span>glasses-status</span>
        <span className="relative flex h-2.5 w-2.5">
          {live && !reduce && (
            <motion.span
              className="absolute inset-0 rounded-full bg-success"
              animate={{ scale: [1, 2.8], opacity: [0.6, 0] }}
              transition={{ duration: 1.2, repeat: Infinity }}
            />
          )}
          <span className={`relative h-2.5 w-2.5 rounded-full transition-colors ${live ? "bg-success" : "bg-line"}`} />
        </span>
      </div>
      <ul className="space-y-0.5 font-mono text-[11px] text-muted" aria-live="polite">
        {log.map((l) => (
          <motion.li key={l} initial={reduce ? false : { opacity: 0, x: -4 }} animate={{ opacity: 1, x: 0 }}>
            {l}
          </motion.li>
        ))}
      </ul>
    </div>
  );
}

function TailscaleMesh() {
  const reduce = useReducedMotion();
  const edges: [number, number, number, number][] = [
    [50, 100, 150, 28],
    [150, 28, 250, 100],
    [50, 100, 250, 100],
  ];
  const nodes = [
    { x: "16.5%", y: "70%", icon: <GlassesIcon className="h-7 w-7" />, label: "Glasses" },
    { x: "50%", y: "20%", icon: <PhoneIcon className="h-7 w-7" />, label: "iPhone" },
    { x: "83.5%", y: "70%", icon: <LaptopIcon className="h-7 w-7" />, label: "Local Mac" },
  ];
  return (
    <div className="flex w-full flex-col items-center">
      <div className="relative h-40 w-full max-w-[300px]">
        <svg viewBox="0 0 300 140" className="absolute inset-0 h-full w-full" aria-hidden>
          {edges.map(([x1, y1, x2, y2], i) => (
            <g key={i}>
              <line x1={x1} y1={y1} x2={x2} y2={y2} stroke="var(--gh-border)" strokeWidth="1.5" />
              {!reduce && (
                <motion.circle
                  r="3.5"
                  fill="var(--gh-accent)"
                  animate={{ cx: [x1, x2, x1], cy: [y1, y2, y1] }}
                  transition={{ duration: 3.6, repeat: Infinity, delay: i * 0.6, ease: "easeInOut" }}
                />
              )}
            </g>
          ))}
        </svg>
        {nodes.map((n) => (
          <div key={n.label} className="absolute flex -translate-x-1/2 -translate-y-1/2 flex-col items-center" style={{ left: n.x, top: n.y }}>
            <span className="rounded-full border border-line bg-bg p-2.5">{n.icon}</span>
          </div>
        ))}
        {nodes.map((n) => (
          <span
            key={n.label + "-l"}
            className="absolute -translate-x-1/2 font-mono text-[11px] text-ink/80"
            style={{ left: n.x, top: n.label === "iPhone" ? "calc(20% + 30px)" : "calc(70% + 30px)" }}
          >
            {n.label}
          </span>
        ))}
      </div>
      <p className="mt-5 font-mono text-[13px]">Zero cloud relay</p>
    </div>
  );
}

export function Bento() {
  return (
    <section className="mx-auto max-w-6xl px-5 py-16 sm:px-8 sm:py-24">
      <span className="font-mono text-[13px] text-accent">Features</span>
      <h2 className="mt-2 text-[30px] font-semibold tracking-[-0.04em] sm:text-[44px]">Built for real-time agents</h2>
      <div className="mt-8 grid gap-4 sm:grid-cols-2 lg:grid-cols-4">
        <Card title="Voice & Vision Live">
          <VoiceVision />
        </Card>
        <Card title="Switch Models Live">
          <SwitchModels />
        </Card>
        <Card title="Proactive MCP" id="mcp">
          <ProactiveMCP />
        </Card>
        <Card title="Private over Tailscale">
          <TailscaleMesh />
        </Card>
      </div>
    </section>
  );
}
