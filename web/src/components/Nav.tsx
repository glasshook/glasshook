"use client";

import { useState } from "react";
import { GithubIcon } from "./icons";

export const REPO_URL = "https://github.com/aacodex401/glasshook";

const links = [
  { href: "#architecture", label: "Architecture" },
  { href: "#demo", label: "Demo" },
  { href: "#mcp", label: "MCP" },
  { href: REPO_URL, label: "GitHub", external: true },
];

export function Nav() {
  const [open, setOpen] = useState(false);
  return (
    <header className="sticky top-0 z-50 border-b border-line/70 bg-bg/80 backdrop-blur-md">
      <nav className="mx-auto flex h-16 max-w-6xl items-center justify-between px-5 sm:px-8" aria-label="Primary">
        <a href="#top" className="flex items-center gap-2.5" aria-label="GlassHook home">
          {/* eslint-disable-next-line @next/next/no-img-element */}
          <img src="/glasshook-mark.svg" alt="" width={30} height={30} className="h-[30px] w-[30px] dark:hidden" />
          {/* eslint-disable-next-line @next/next/no-img-element */}
          <img src="/glasshook-mark-dark.svg" alt="" width={30} height={30} className="hidden h-[30px] w-[30px] dark:block" />
          <span className="text-[19px] font-semibold tracking-[-0.02em]">GlassHook</span>
        </a>

        <ul className="hidden items-center gap-8 text-[15px] text-ink/80 md:flex">
          {links.map((l) => (
            <li key={l.label}>
              <a
                href={l.href}
                className="transition-colors hover:text-ink"
                {...(l.external ? { target: "_blank", rel: "noreferrer" } : {})}
              >
                {l.label}
              </a>
            </li>
          ))}
        </ul>

        <div className="flex items-center gap-2">
          <a
            href="#quickstart"
            className="inline-flex h-10 items-center rounded-pill bg-ink px-5 text-[14px] font-medium text-bg transition-opacity hover:opacity-85"
          >
            Get Started
          </a>
          <button
            type="button"
            className="inline-flex h-10 w-10 items-center justify-center rounded-pill border border-line md:hidden"
            aria-expanded={open}
            aria-controls="mobile-menu"
            aria-label="Toggle menu"
            onClick={() => setOpen((v) => !v)}
          >
            <span className="flex flex-col gap-[5px]">
              <span className="block h-[1.5px] w-4 bg-ink" />
              <span className="block h-[1.5px] w-4 bg-ink" />
            </span>
          </button>
        </div>
      </nav>
      {open && (
        <ul id="mobile-menu" className="border-t border-line bg-bg px-5 py-3 md:hidden">
          {links.map((l) => (
            <li key={l.label}>
              <a
                href={l.href}
                className="flex h-11 items-center gap-2 text-[16px]"
                onClick={() => setOpen(false)}
                {...(l.external ? { target: "_blank", rel: "noreferrer" } : {})}
              >
                {l.external && <GithubIcon className="h-4 w-4" />}
                {l.label}
              </a>
            </li>
          ))}
        </ul>
      )}
    </header>
  );
}
