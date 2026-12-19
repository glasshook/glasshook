"use client";

import { motion, useReducedMotion } from "framer-motion";
import { CopyPill } from "./CopyPill";
import { PlayIcon } from "./icons";
import { SignalStage } from "./SignalStage";

export function Hero() {
  const reduce = useReducedMotion();
  const rise = (delay: number) =>
    reduce
      ? {}
      : {
          initial: { opacity: 0, y: 14 },
          animate: { opacity: 1, y: 0 },
          transition: { duration: 0.6, delay, ease: [0.16, 1, 0.3, 1] as const },
        };

  function watchDemo() {
    const el = document.getElementById("demo");
    if (!el) return;
    el.scrollIntoView({ behavior: reduce ? "auto" : "smooth", block: "start" });
    window.dispatchEvent(new CustomEvent("glasshook:play-demo"));
  }

  return (
    <section id="top" className="mx-auto max-w-6xl px-5 pb-16 pt-14 sm:px-8 sm:pb-24 sm:pt-24">
      <div className="flex flex-col items-center text-center">
        <motion.h1
          {...rise(0)}
          className="text-balance text-[40px] font-semibold leading-[1.04] tracking-[-0.045em] sm:whitespace-nowrap sm:text-[60px] lg:text-[72px]"
        >
          Hook your glasses to any agent.
        </motion.h1>
        <motion.p {...rise(0.08)} className="mt-5 max-w-2xl text-pretty text-[17px] text-muted sm:text-[22px]">
          Open-source real-time voice, vision &amp; MCP bridge for smart glasses.
        </motion.p>
        <motion.div {...rise(0.16)} className="mt-8 flex w-full flex-col items-center justify-center gap-3 sm:w-auto sm:flex-row">
          <CopyPill />
          <button
            type="button"
            onClick={watchDemo}
            className="inline-flex h-12 items-center gap-2.5 rounded-pill border border-line bg-bg px-5 text-[15px] font-medium transition-colors hover:border-ink/30"
          >
            <PlayIcon className="h-4 w-4 text-accent" />
            Watch 30s Demo
          </button>
        </motion.div>
      </div>

      <motion.div {...rise(0.26)} className="mt-12 sm:mt-16">
        <SignalStage />
      </motion.div>
    </section>
  );
}
