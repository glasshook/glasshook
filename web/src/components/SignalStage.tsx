"use client";

import { useEffect, useState } from "react";
import { motion, useReducedMotion } from "framer-motion";
import { GlassesIcon, LaptopIcon, PhoneIcon } from "./icons";

export type Chip = "grok" | "gpt" | "mcp";

const HOP_MS = 1200; // tokens.motion.duration.hop

function Mark({ active }: { active: boolean }) {
  return (
    <div className="relative h-12 w-12 sm:h-16 sm:w-16">
      {/* eslint-disable-next-line @next/next/no-img-element */}
      <img src="/glasshook-mark.svg" alt="" className="h-full w-full dark:hidden" />
      {/* eslint-disable-next-line @next/next/no-img-element */}
      <img src="/glasshook-mark-dark.svg" alt="" className="hidden h-full w-full dark:block" />
      {active && (
        <motion.span
          key="pulse"
          className="absolute inset-[-6px] rounded-full border border-accent"
          initial={{ opacity: 0.9, scale: 0.85 }}
          animate={{ opacity: 0, scale: 1.25 }}
          transition={{ duration: 0.8, ease: "easeOut" }}
        />
      )}
    </div>
  );
}

function Waveform({ bars = 7, className = "" }: { bars?: number; className?: string }) {
  const reduce = useReducedMotion();
  return (
    <span className={`inline-flex h-4 items-center gap-[2px] ${className}`} aria-hidden>
      {Array.from({ length: bars }).map((_, i) => (
        <motion.span
          key={i}
          className="block w-[2px] rounded-full bg-accent"
          style={{ height: 4 + ((i * 7) % 11) }}
          animate={reduce ? undefined : { scaleY: [0.4, 1.2, 0.6, 1, 0.4] }}
          transition={{ duration: 1.4, repeat: Infinity, delay: i * 0.09, ease: "easeInOut" }}
        />
      ))}
    </span>
  );
}

function Node({
  icon,
  label,
  active,
  children,
}: {
  icon: React.ReactNode;
  label: string;
  active: boolean;
  children?: React.ReactNode;
}) {
  return (
    <div className="relative flex flex-col items-center gap-3 text-center">
      <div className="relative flex h-14 items-center justify-center sm:h-[72px]">
        {icon}
        {active && label !== "GlassHook Bridge" && (
          <motion.span
            className="absolute inset-[-8px] rounded-full border border-accent"
            initial={{ opacity: 0.8, scale: 0.8 }}
            animate={{ opacity: 0, scale: 1.3 }}
            transition={{ duration: 0.8, ease: "easeOut" }}
          />
        )}
      </div>
      <div className="text-[12px] font-medium tracking-[-0.01em] sm:text-[17px]">{label}</div>
      <div className="flex min-h-7 items-center justify-center">{children}</div>
    </div>
  );
}

function Connector({ index, step, reduce }: { index: number; step: number; reduce: boolean }) {
  // step: 0..5 — the dot travels connector (step % 3) while step < 3? Use cycle of 4 positions.
  const traveling = !reduce && step === index;
  const passed = reduce || step > index;
  return (
    <div className="relative mt-7 h-px self-start sm:mt-9" aria-hidden>
      <div className="absolute inset-x-0 top-0 h-px bg-line" />
      <div
        className="absolute inset-y-0 left-0 h-px bg-accent/40 transition-[width] duration-500"
        style={{ width: passed ? "100%" : "0%" }}
      />
      {traveling && (
        <motion.span
          className="absolute top-1/2 h-2.5 w-2.5 -translate-x-1/2 -translate-y-1/2 rounded-full bg-accent shadow-[0_0_0_4px_color-mix(in_srgb,var(--gh-accent)_15%,transparent)]"
          initial={{ left: "0%" }}
          animate={{ left: "100%" }}
          transition={{ duration: HOP_MS / 1000, ease: [0.4, 0, 0.2, 1] }}
        />
      )}
      {!traveling && (
        <span
          className={`absolute top-1/2 h-2 w-2 -translate-x-1/2 -translate-y-1/2 rounded-full ${
            passed ? "bg-accent/60" : "bg-accent"
          }`}
          style={{ left: passed ? "100%" : "50%", opacity: passed ? 0 : 1 }}
        />
      )}
    </div>
  );
}

export function SignalStage() {
  const reduce = useReducedMotion() ?? false;
  // step 0,1,2 = dot travelling connector 0,1,2 ; step 3 = arrived at agent (pause)
  const [step, setStep] = useState(reduce ? 3 : 0);
  const [chip, setChip] = useState<Chip>("grok");

  useEffect(() => {
    if (reduce) return;
    const id = window.setInterval(() => setStep((s) => (s + 1) % 4), HOP_MS);
    return () => window.clearInterval(id);
  }, [reduce]);

  const arrivedAt = (node: number) => reduce || step === node || (node === 0 && step === 3);

  const chipCls = (c: Chip) =>
    `rounded-md px-2 py-1 font-mono text-[11px] transition-colors sm:text-[12px] ${
      chip === c ? "bg-accent text-white" : "text-ink/80 hover:bg-surface"
    }`;

  return (
    <div className="hairline-grid relative overflow-hidden rounded-md border border-line bg-bg/60 p-4 sm:p-8">
      <div className="mb-6 flex items-center justify-between sm:mb-8">
        <span className="font-mono text-[12px] text-muted sm:text-[13px]">Live pipeline</span>
        <span className="inline-flex items-center gap-2 font-mono text-[11px] text-muted">
          <span className="h-1.5 w-1.5 rounded-full bg-success" /> live
        </span>
      </div>

      <div className="grid grid-cols-[1fr_0.4fr_1fr_0.4fr_1.25fr_0.4fr_1fr] items-start gap-x-1 sm:gap-x-3">
        <Node icon={<GlassesIcon className="h-11 w-11 sm:h-14 sm:w-14" />} label="Smart Glasses" active={arrivedAt(0) && step !== 3}>
          <span className="flex items-center gap-2">
            <Waveform />
            <span className="hidden h-5 w-5 items-center justify-center rounded-full border border-accent sm:inline-flex">
              <span className="h-1.5 w-1.5 rounded-full bg-accent" />
            </span>
          </span>
        </Node>
        <Connector index={0} step={step} reduce={reduce} />
        <Node icon={<PhoneIcon className="h-11 w-11 sm:h-14 sm:w-14" />} label="iPhone App" active={step === 1}>
          <span className="rounded-md border border-line bg-bg px-2 py-1 font-mono text-[10px] sm:text-[12px]">
            WebRTC · 15 fps
          </span>
        </Node>
        <Connector index={1} step={step} reduce={reduce} />
        <Node icon={<Mark active={step === 2} />} label="GlassHook Bridge" active={step === 2}>
          <span className="flex flex-wrap items-center justify-center gap-1" role="group" aria-label="Provider">
            {(
              [
                ["grok", "Grok Voice"],
                ["gpt", "GPT-Live"],
                ["mcp", "MCP"],
              ] as [Chip, string][]
            ).map(([c, l]) => (
              <button key={c} type="button" onClick={() => setChip(c)} className={chipCls(c)} aria-pressed={chip === c}>
                {l}
              </button>
            ))}
          </span>
        </Node>
        <Connector index={2} step={step} reduce={reduce} />
        <Node icon={<LaptopIcon className="h-11 w-11 sm:h-14 sm:w-14" />} label="Your Agent" active={step === 3}>
          <span className="inline-flex items-center gap-1.5 rounded-md border border-line bg-bg px-2 py-1 font-mono text-[10px] sm:text-[12px]">
            <span className="hidden sm:inline">POST /speak ·</span>
            <span>200 OK</span>
            <motion.span
              className="h-1.5 w-1.5 rounded-full bg-success"
              animate={reduce ? undefined : { scale: step === 3 ? [1, 1.8, 1] : 1 }}
              transition={{ duration: 0.6 }}
            />
          </span>
        </Node>
      </div>

      <p className="mt-6 text-center font-mono text-[11px] text-muted sm:mt-8 sm:text-[12px]" aria-live="polite">
        {chip === "grok" && "Grok Voice · speech-to-speech over WebSocket · vision via inspect_view"}
        {chip === "gpt" && "GPT-Live · WebRTC audio + live video from the glasses camera"}
        {chip === "mcp" && "MCP · agents call glasses_status and glasses_speak on POST /mcp"}
      </p>
    </div>
  );
}
