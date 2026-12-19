"use client";

import { useState } from "react";
import { CheckIcon, CopyIcon } from "./icons";

export const CLONE_CMD = "git clone https://github.com/aacodex401/glasshook.git";

export function CopyPill({ command = CLONE_CMD, display }: { command?: string; display?: string }) {
  const [copied, setCopied] = useState(false);

  async function copy() {
    try {
      await navigator.clipboard.writeText(command);
    } catch {
      const ta = document.createElement("textarea");
      ta.value = command;
      document.body.appendChild(ta);
      ta.select();
      document.execCommand("copy");
      ta.remove();
    }
    setCopied(true);
    window.setTimeout(() => setCopied(false), 1800);
  }

  return (
    <button
      type="button"
      onClick={copy}
      className="group inline-flex h-12 max-w-full items-center gap-3 rounded-pill border border-line bg-bg px-5 font-mono text-[13px] text-ink transition-colors hover:border-ink/30 sm:text-[14px]"
      aria-label={copied ? "Copied" : `Copy: ${command}`}
    >
      <span className="truncate">{display ?? command.replace("https://github.com/", "")}</span>
      <span className={`shrink-0 ${copied ? "text-success" : "text-muted group-hover:text-ink"}`}>
        {copied ? <CheckIcon className="h-4 w-4" /> : <CopyIcon className="h-4 w-4" />}
      </span>
      <span className="sr-only" aria-live="polite">
        {copied ? "Copied to clipboard" : ""}
      </span>
    </button>
  );
}
