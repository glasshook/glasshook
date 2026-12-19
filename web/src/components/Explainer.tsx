"use client";

import { useCallback, useEffect, useRef, useState } from "react";
import { AnimatePresence, motion, useReducedMotion } from "framer-motion";
import { GlassesIcon, LaptopIcon, PauseIcon, PhoneIcon, PlayIcon, ReplayIcon, TerminalIcon } from "./icons";

const DURATION = 30;

const BEATS = [
  { start: 0, end: 5, title: "Problem", caption: "Your glasses see and hear. Your agents can't." },
  { start: 5, end: 12, title: "Hook", caption: "GlassHook hooks them together." },
  { start: 12, end: 19, title: "Real-time", caption: "Real-time voice & vision — switch models live." },
  { start: 19, end: 25, title: "Proactive MCP", caption: "Agents speak back through MCP." },
  { start: 25, end: 30, title: "Private + OSS", caption: "Private over Tailscale. Open source." },
];

const fmt = (s: number) => {
  const v = Math.max(0, Math.min(DURATION, s));
  const m = Math.floor(v / 60);
  const sec = Math.floor(v);
  return `${String(m).padStart(2, "0")}:${String(sec).padStart(2, "0")}`;
};

const spring = { type: "spring" as const, stiffness: 220, damping: 28 };

function MarkImg({ className = "" }: { className?: string }) {
  return (
    <>
      {/* eslint-disable-next-line @next/next/no-img-element */}
      <img src="/glasshook-mark.svg" alt="" className={`${className} dark:hidden`} />
      {/* eslint-disable-next-line @next/next/no-img-element */}
      <img src="/glasshook-mark-dark.svg" alt="" className={`hidden ${className} dark:block`} />
    </>
  );
}

function Link({ delay = 0 }: { delay?: number }) {
  return (
    <div className="relative h-px w-8 shrink-0 bg-line sm:w-20">
      <motion.span
        className="absolute left-1/2 top-1/2 h-2 w-2 -translate-x-1/2 -translate-y-1/2 rounded-full bg-accent"
        initial={{ scale: 0 }}
        animate={{ scale: 1 }}
        transition={{ ...spring, delay }}
      />
    </div>
  );
}

function BeatProblem() {
  return (
    <div className="flex flex-col items-center gap-6 text-center">
      <div className="flex items-center gap-6 sm:gap-12">
        <motion.div initial={{ opacity: 0, x: -20 }} animate={{ opacity: 1, x: 0 }} transition={spring}>
          <GlassesIcon className="h-16 w-16 sm:h-24 sm:w-24" />
        </motion.div>
        <motion.div
          className="flex items-center gap-1"
          initial={{ opacity: 0 }}
          animate={{ opacity: 1 }}
          transition={{ delay: 0.4 }}
        >
          {[0, 1, 2].map((i) => (
            <motion.span
              key={i}
              className="h-1.5 w-1.5 rounded-full bg-muted"
              animate={{ opacity: [0.2, 1, 0.2] }}
              transition={{ duration: 1.2, repeat: Infinity, delay: i * 0.2 }}
            />
          ))}
          <span className="mx-2 font-mono text-lg text-muted">✕</span>
        </motion.div>
        <motion.div initial={{ opacity: 0, x: 20 }} animate={{ opacity: 1, x: 0 }} transition={{ ...spring, delay: 0.2 }}>
          <TerminalIcon className="h-16 w-16 text-muted sm:h-24 sm:w-24" />
        </motion.div>
      </div>
      <motion.p
        className="text-balance text-[22px] font-semibold tracking-[-0.03em] sm:text-[34px]"
        initial={{ opacity: 0, y: 10 }}
        animate={{ opacity: 1, y: 0 }}
        transition={{ delay: 0.5 }}
      >
        Your glasses see and hear. <span className="text-muted">Your agents can&apos;t.</span>
      </motion.p>
    </div>
  );
}

function BeatHook() {
  const nodes = [
    <MarkImg key="m" className="h-14 w-14 sm:h-24 sm:w-24" />,
    <GlassesIcon key="g" className="h-12 w-12 sm:h-20 sm:w-20" />,
    <PhoneIcon key="p" className="h-12 w-12 sm:h-20 sm:w-20" />,
    <TerminalIcon key="t" className="h-12 w-12 sm:h-20 sm:w-20" />,
  ];
  return (
    <div className="flex items-center justify-center">
      {nodes.map((n, i) => (
        <div key={i} className="flex items-center">
          {i > 0 && (
            <motion.div
              initial={{ scaleX: 0, opacity: 0 }}
              animate={{ scaleX: 1, opacity: 1 }}
              transition={{ duration: 0.5, delay: 0.6 + i * 0.5 }}
              style={{ originX: 0 }}
            >
              <Link delay={0.9 + i * 0.5} />
            </motion.div>
          )}
          <motion.div
            initial={i === 0 ? { opacity: 0, scale: 0.6, rotate: -30 } : { opacity: 0, y: 16 }}
            animate={{ opacity: 1, scale: 1, rotate: 0, y: 0 }}
            transition={{ ...spring, delay: i * 0.5 }}
          >
            {n}
          </motion.div>
        </div>
      ))}
    </div>
  );
}

function BeatRealtime({ local }: { local: number }) {
  const gpt = local > 3.5;
  return (
    <div className="flex flex-col items-center gap-6">
      <div className="relative flex h-36 w-56 items-center justify-center sm:h-44 sm:w-72">
        {[
          "left-0 top-0 border-l-2 border-t-2",
          "right-0 top-0 border-r-2 border-t-2",
          "left-0 bottom-0 border-b-2 border-l-2",
          "right-0 bottom-0 border-b-2 border-r-2",
        ].map((c, i) => (
          <motion.span
            key={c}
            className={`absolute h-6 w-6 border-accent ${c}`}
            animate={{ x: [0, i % 2 ? -4 : 4, 0], y: [0, i < 2 ? 4 : -4, 0] }}
            transition={{ duration: 2.2, repeat: Infinity, ease: "easeInOut" }}
          />
        ))}
        <GlassesIcon className="h-16 w-16 sm:h-20 sm:w-20" />
        <span className="absolute bottom-2 right-3 font-mono text-[11px] text-muted">WebRTC · 15 fps</span>
      </div>
      <div className="relative flex rounded-pill border border-line bg-surface p-1 font-mono text-[13px]">
        <motion.span
          className="absolute inset-y-1 w-[calc(50%-4px)] rounded-pill bg-accent"
          animate={{ x: gpt ? "100%" : "0%" }}
          transition={{ type: "spring", stiffness: 420, damping: 32 }}
        />
        <span className={`relative z-10 px-4 py-1.5 transition-colors ${gpt ? "text-ink" : "text-white"}`}>Grok Voice</span>
        <span className={`relative z-10 px-4 py-1.5 transition-colors ${gpt ? "text-white" : "text-ink"}`}>GPT-Live</span>
      </div>
    </div>
  );
}

function BeatMCP({ local }: { local: number }) {
  const text = "POST /speak";
  const typed = Math.min(text.length, Math.floor(local * 8));
  const ok = local > 1.8;
  const ripple = local > 2.8;
  return (
    <div className="flex w-full max-w-md flex-col gap-3 font-mono">
      <div className="rounded-sm border border-line bg-ink px-4 py-3 text-[14px] text-white sm:text-[16px]">
        <span className="text-white/50">$ </span>
        {text.slice(0, typed)}
        <motion.span className="inline-block w-[7px] bg-white/80" animate={{ opacity: [1, 0, 1] }} transition={{ duration: 0.8, repeat: Infinity }}>
          &nbsp;
        </motion.span>
        <AnimatePresence>
          {ok && (
            <motion.div initial={{ opacity: 0, y: 6 }} animate={{ opacity: 1, y: 0 }} className="mt-1 text-success">
              → 200 OK
            </motion.div>
          )}
        </AnimatePresence>
      </div>
      <div className="flex items-center justify-between rounded-sm border border-line bg-bg px-4 py-3 text-[13px] sm:text-[14px]">
        <span>glasses_speak → “Dinner is ready”</span>
        <span className="relative flex h-2.5 w-2.5">
          {ripple && (
            <motion.span
              className="absolute inset-0 rounded-full bg-success"
              initial={{ scale: 1, opacity: 0.7 }}
              animate={{ scale: 3, opacity: 0 }}
              transition={{ duration: 1, repeat: Infinity }}
            />
          )}
          <span className={`relative h-2.5 w-2.5 rounded-full ${ripple ? "bg-success" : "bg-line"}`} />
        </span>
      </div>
    </div>
  );
}

function BeatPrivate({ local }: { local: number }) {
  const clone = "git clone glasshook";
  const typed = Math.min(clone.length, Math.floor(Math.max(0, local - 1.2) * 12));
  return (
    <div className="flex flex-col items-center gap-5">
      <div className="relative h-32 w-64 sm:h-36 sm:w-80">
        <svg viewBox="0 0 320 150" className="absolute inset-0 h-full w-full" aria-hidden>
          {[
            [60, 105, 160, 30],
            [160, 30, 260, 105],
            [60, 105, 260, 105],
          ].map(([x1, y1, x2, y2], i) => (
            <g key={i}>
              <line x1={x1} y1={y1} x2={x2} y2={y2} stroke="var(--gh-border)" strokeWidth="1.5" />
              <motion.circle
                r="3.5"
                fill="var(--gh-accent)"
                animate={{ cx: [x1, x2], cy: [y1, y2] }}
                transition={{ duration: 1.8, repeat: Infinity, delay: i * 0.4, ease: "easeInOut" }}
              />
            </g>
          ))}
        </svg>
        <div className="absolute left-[19%] top-[70%] -translate-x-1/2 -translate-y-1/2 rounded-full border border-line bg-bg p-2">
          <GlassesIcon className="h-7 w-7" />
        </div>
        <div className="absolute left-1/2 top-[20%] -translate-x-1/2 -translate-y-1/2 rounded-full border border-line bg-bg p-2">
          <PhoneIcon className="h-7 w-7" />
        </div>
        <div className="absolute left-[81%] top-[70%] -translate-x-1/2 -translate-y-1/2 rounded-full border border-line bg-bg p-2">
          <LaptopIcon className="h-7 w-7" />
        </div>
      </div>
      <span className="font-mono text-[12px] text-muted">Tailscale mesh · Zero cloud relay</span>
      <div className="flex flex-col items-center gap-3 sm:flex-row sm:gap-6">
        <span className="rounded-sm border border-line bg-surface px-3 py-1.5 font-mono text-[12px] sm:text-[13px]">
          $ {clone}
          {typed < clone.length ? "▍" : ""}
        </span>
        <motion.span
          className="flex items-center gap-2 text-[18px] font-semibold tracking-[-0.02em]"
          initial={{ opacity: 0 }}
          animate={{ opacity: local > 2.6 ? 1 : 0 }}
        >
          <MarkImg className="h-7 w-7" />
          glasshook.dev
        </motion.span>
      </div>
    </div>
  );
}

export function Explainer() {
  const reduce = useReducedMotion() ?? false;
  const [t, setT] = useState(0);
  const [playing, setPlaying] = useState(false);
  const [started, setStarted] = useState(false);
  const raf = useRef<number | null>(null);
  const last = useRef<number>(0);
  const stageRef = useRef<HTMLDivElement>(null);

  const stop = useCallback(() => {
    if (raf.current !== null) cancelAnimationFrame(raf.current);
    raf.current = null;
  }, []);

  useEffect(() => {
    if (!playing) {
      stop();
      return;
    }
    last.current = performance.now();
    const tick = (now: number) => {
      const dt = (now - last.current) / 1000;
      last.current = now;
      setT((prev) => {
        const next = prev + dt;
        if (next >= DURATION) {
          setPlaying(false);
          return DURATION;
        }
        return next;
      });
      raf.current = requestAnimationFrame(tick);
    };
    raf.current = requestAnimationFrame(tick);
    return stop;
  }, [playing, stop]);

  const play = useCallback(() => {
    setStarted(true);
    setT((prev) => (prev >= DURATION ? 0 : prev));
    setPlaying(true);
  }, []);

  useEffect(() => {
    const onPlay = () => play();
    window.addEventListener("glasshook:play-demo", onPlay);
    return () => window.removeEventListener("glasshook:play-demo", onPlay);
  }, [play]);

  // Autoplay once when scrolled into view (unless reduced motion)
  useEffect(() => {
    if (reduce || started) return;
    const el = stageRef.current;
    if (!el) return;
    const io = new IntersectionObserver(
      (entries) => {
        if (entries.some((e) => e.isIntersecting)) {
          play();
          io.disconnect();
        }
      },
      { threshold: 0.6 },
    );
    io.observe(el);
    return () => io.disconnect();
  }, [reduce, started, play]);

  const beatIndex = Math.max(0, BEATS.findIndex((b) => t < b.end));
  const beat = BEATS[beatIndex === -1 ? BEATS.length - 1 : beatIndex];
  const local = t - beat.start;
  const ended = t >= DURATION;
  const pct = (t / DURATION) * 100;

  return (
    <section id="demo" className="scroll-mt-20 border-t border-line bg-surface/40">
      <div className="mx-auto max-w-6xl px-5 py-16 sm:px-8 sm:py-24">
        <div className="mb-8 text-center">
          <span className="font-mono text-[12px] text-accent sm:text-[13px]">Demo</span>
          <h2 className="mt-2 text-[27px] font-semibold tracking-[-0.04em] sm:text-[48px]">How GlassHook works in 30s</h2>
        </div>

        <div ref={stageRef} className="overflow-hidden rounded-md border border-line bg-bg">
          <div className="relative flex aspect-[4/5] items-center justify-center px-5 py-8 sm:aspect-[16/8] sm:px-10">
            <AnimatePresence mode="wait">
              <motion.div
                key={beat.title}
                className="flex w-full items-center justify-center"
                initial={reduce ? false : { opacity: 0, y: 12 }}
                animate={{ opacity: 1, y: 0 }}
                exit={reduce ? undefined : { opacity: 0, y: -12 }}
                transition={{ duration: 0.35 }}
              >
                {beatIndex === 0 && <BeatProblem />}
                {beatIndex === 1 && <BeatHook />}
                {beatIndex === 2 && <BeatRealtime local={local} />}
                {beatIndex === 3 && <BeatMCP local={local} />}
                {beatIndex === 4 && <BeatPrivate local={local} />}
              </motion.div>
            </AnimatePresence>

            {!playing && !started && (
              <button
                type="button"
                onClick={play}
                className="absolute inset-0 flex items-center justify-center bg-bg/40"
                aria-label="Play the 30 second explainer"
              >
                <span className="flex h-16 w-16 items-center justify-center rounded-full bg-ink text-bg shadow-lg">
                  <PlayIcon className="ml-1 h-7 w-7" />
                </span>
              </button>
            )}
          </div>

          <div className="flex items-center gap-3 border-t border-line px-4 py-3 sm:gap-4 sm:px-6">
            <button
              type="button"
              onClick={() => {
                if (playing) setPlaying(false);
                else if (ended) {
                  setT(0);
                  play();
                } else play();
              }}
              className="flex h-10 w-10 shrink-0 items-center justify-center rounded-full bg-ink text-bg"
              aria-label={playing ? "Pause" : ended ? "Replay" : "Play"}
            >
              {playing ? <PauseIcon className="h-4 w-4" /> : ended ? <ReplayIcon className="h-5 w-5" /> : <PlayIcon className="ml-0.5 h-4 w-4" />}
            </button>
            <button
              type="button"
              onClick={() => {
                setT(0);
                play();
              }}
              className="flex h-10 w-10 shrink-0 items-center justify-center rounded-full border border-line text-ink hover:border-ink/30"
              aria-label="Replay from start"
            >
              <ReplayIcon className="h-5 w-5" />
            </button>
            <input
              type="range"
              min={0}
              max={DURATION}
              step={0.05}
              value={t}
              onChange={(e) => {
                setStarted(true);
                setT(Number(e.target.value));
              }}
              className="gh-range min-w-0 flex-1"
              style={{ ["--p" as string]: `${pct}%` }}
              aria-label="Explainer timeline"
              aria-valuetext={`${fmt(t)} of ${fmt(DURATION)}`}
            />
            <span className="shrink-0 font-mono text-[12px] tabular-nums text-muted sm:text-[13px]">
              {fmt(t)} <span className="text-line">/</span> {fmt(DURATION)}
            </span>
          </div>

          <div className="flex flex-wrap items-center gap-2 border-t border-line px-4 py-3 sm:px-6">
            {BEATS.map((b, i) => (
              <button
                key={b.title}
                type="button"
                onClick={() => {
                  setStarted(true);
                  setT(b.start + 0.01);
                }}
                className={`rounded-pill border px-3 py-1 font-mono text-[11px] transition-colors sm:text-[12px] ${
                  i === beatIndex ? "border-accent bg-accent text-white" : "border-line text-muted hover:text-ink"
                }`}
                aria-current={i === beatIndex ? "step" : undefined}
              >
                {i + 1}. {b.title}
              </button>
            ))}
            <span className="ml-auto hidden text-[13px] text-muted sm:block">{beat.caption}</span>
          </div>
        </div>
        <p className="mt-3 text-center text-[13px] text-muted sm:hidden">{beat.caption}</p>
      </div>
    </section>
  );
}
