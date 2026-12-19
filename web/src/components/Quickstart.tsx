import { REPO_URL } from "./Nav";
import { GithubIcon } from "./icons";

const steps = [
  {
    n: "01",
    title: "Run the bridge",
    desc: "Python 3.9+, standard library only. Default port 8799.",
    code: ["git clone https://github.com/aacodex401/glasshook.git", "cd glasshook/bridge", "cp .env.example .env", "./run.sh bg", "curl http://127.0.0.1:8799/health"],
  },
  {
    n: "02",
    title: "Build the iOS app",
    desc: "Xcode 26.4+, iPhone on iOS 17.2+, Meta smart glasses paired.",
    code: ["open ios/GlassHook/GlassHook.xcodeproj", "# set your Team under Signing & Capabilities", "# enter your bridge URL in the app"],
  },
  {
    n: "03",
    title: "Let agents speak",
    desc: "MCP tools glasses_status and glasses_speak over POST /mcp.",
    code: ['curl -s http://YOUR-BRIDGE-HOST:8799/mcp \\', '  -H "Authorization: Bearer $SPEAK_BEARER_TOKEN" \\', '  -H "Content-Type: application/json" \\', '  -d \'{"jsonrpc":"2.0","id":1,"method":"tools/call",\'', '       "params":{"name":"glasses_speak",\'', '                 "arguments":{"text":"Dinner is ready"}}}\''],
  },
];

const arch = [
  ["Smart glasses", "Bluetooth / Wi-Fi · Meta Wearables DAT", "GlassHook iOS app"],
  ["iOS app", "WebSocket · ephemeral token", "xAI Grok Voice"],
  ["iOS app", "WebRTC · audio + live video", "OpenAI GPT-Live"],
  ["iOS app", "HTTP", "glasses-bridge (:8799)"],
  ["MCP clients / agents", "POST /mcp · /speak · /status", "glasses-bridge"],
  ["glasses-bridge", "SSE /events · proactive audio", "iOS app → glasses"],
];

export function Quickstart() {
  return (
    <>
      <section id="architecture" className="scroll-mt-20 border-t border-line bg-surface/40">
        <div className="mx-auto grid max-w-6xl gap-10 px-5 py-16 sm:px-8 sm:py-24 lg:grid-cols-[0.8fr_1.2fr]">
          <div>
            <span className="font-mono text-[13px] text-accent">Architecture</span>
            <h2 className="mt-2 text-[30px] font-semibold tracking-[-0.04em] sm:text-[44px]">Glasses, iPhone, bridge, agents.</h2>
            <p className="mt-4 text-[16px] leading-relaxed text-muted">
              API keys and webhook secrets stay on the bridge host. The iOS app only receives short-lived credentials.
              Reach the bridge away from home over Tailscale — zero cloud relay.
            </p>
          </div>
          <div className="overflow-hidden rounded-md border border-line bg-bg">
            <ul className="divide-y divide-line font-mono text-[12px] sm:text-[13px]">
              {arch.map(([a, via, b]) => (
                <li key={a + via} className="grid grid-cols-1 gap-1 px-4 py-3 sm:grid-cols-[1fr_auto_1fr] sm:items-center sm:gap-3">
                  <span className="text-ink">{a}</span>
                  <span className="text-muted">
                    <span className="text-accent">→</span> {via} <span className="text-accent">→</span>
                  </span>
                  <span className="text-ink sm:text-right">{b}</span>
                </li>
              ))}
            </ul>
          </div>
        </div>
      </section>

      <section id="quickstart" className="scroll-mt-20 border-t border-line">
        <div className="mx-auto max-w-6xl px-5 py-16 sm:px-8 sm:py-24">
          <span className="font-mono text-[13px] text-accent">Quickstart</span>
          <h2 className="mt-2 text-[30px] font-semibold tracking-[-0.04em] sm:text-[44px]">Up and running in minutes</h2>
          <div className="mt-8 grid gap-4 lg:grid-cols-3">
            {steps.map((s) => (
              <div key={s.n} className="flex flex-col rounded-md border border-line bg-bg p-5">
                <div className="flex items-baseline gap-3">
                  <span className="font-mono text-[12px] text-accent">{s.n}</span>
                  <h3 className="text-[18px] font-semibold tracking-[-0.02em]">{s.title}</h3>
                </div>
                <p className="mt-2 text-[14px] text-muted">{s.desc}</p>
                <pre className="mt-4 overflow-x-auto rounded-sm border border-line bg-surface p-3 font-mono text-[12px] leading-6 text-ink">
                  <code>{s.code.join("\n")}</code>
                </pre>
              </div>
            ))}
          </div>
        </div>
      </section>

      <footer className="border-t border-line">
        <div className="mx-auto flex max-w-6xl flex-col gap-6 px-5 py-10 sm:flex-row sm:items-center sm:justify-between sm:px-8">
          <div className="flex items-center gap-2.5">
            {/* eslint-disable-next-line @next/next/no-img-element */}
            <img src="/glasshook-mark.svg" alt="" width={24} height={24} className="h-6 w-6 dark:hidden" />
            {/* eslint-disable-next-line @next/next/no-img-element */}
            <img src="/glasshook-mark-dark.svg" alt="" width={24} height={24} className="hidden h-6 w-6 dark:block" />
            <span className="font-semibold tracking-[-0.02em]">GlassHook</span>
            <span className="font-mono text-[12px] text-muted">glasshook.dev</span>
          </div>
          <div className="flex flex-wrap items-center gap-x-6 gap-y-2 text-[13px] text-muted">
            <a href={REPO_URL} target="_blank" rel="noreferrer" className="inline-flex items-center gap-1.5 hover:text-ink">
              <GithubIcon className="h-4 w-4" /> GitHub
            </a>
            <a href={`${REPO_URL}/blob/main/LICENSE`} target="_blank" rel="noreferrer" className="hover:text-ink">
              MIT License
            </a>
            <span>Not affiliated with Meta, Oakley, xAI or OpenAI.</span>
          </div>
        </div>
      </footer>
    </>
  );
}
