import type { Metadata, Viewport } from "next";
import { Geist, Geist_Mono } from "next/font/google";
import "./globals.css";

const geistSans = Geist({
  variable: "--font-geist-sans",
  subsets: ["latin"],
  display: "swap",
});

const geistMono = Geist_Mono({
  variable: "--font-geist-mono",
  subsets: ["latin"],
  display: "swap",
});

const title = "GlassHook — Hook your glasses to any agent";
const description =
  "Open-source real-time voice, vision & MCP bridge for smart glasses. Connect Meta smart glasses to Grok Voice, GPT-Live and any backend agent.";

export const metadata: Metadata = {
  metadataBase: new URL("https://glasshook.dev"),
  title: {
    default: title,
    template: "%s · GlassHook",
  },
  description,
  applicationName: "GlassHook",
  keywords: ["GlassHook", "smart glasses", "MCP", "Grok Voice", "GPT-Live", "WebRTC", "open source"],
  alternates: { canonical: "/" },
  icons: {
    icon: [
      { url: "/favicon.ico", sizes: "any" },
      { url: "/favicon-32x32.png", type: "image/png", sizes: "32x32" },
      { url: "/favicon-16x16.png", type: "image/png", sizes: "16x16" },
      { url: "/glasshook-mark.svg", type: "image/svg+xml" },
    ],
    apple: [{ url: "/apple-touch-icon.png", sizes: "180x180" }],
  },
  manifest: "/site.webmanifest",
  openGraph: {
    type: "website",
    url: "https://glasshook.dev",
    siteName: "GlassHook",
    title,
    description,
    images: [{ url: "/og-card.png", width: 1280, height: 640, alt: "GlassHook" }],
  },
  twitter: {
    card: "summary_large_image",
    title,
    description,
    images: ["/og-card.png"],
  },
};

export const viewport: Viewport = {
  themeColor: [
    { media: "(prefers-color-scheme: light)", color: "#FFFFFF" },
    { media: "(prefers-color-scheme: dark)", color: "#09090B" },
  ],
  width: "device-width",
  initialScale: 1,
};

export default function RootLayout({ children }: LayoutProps<"/">) {
  return (
    <html lang="en" className={`${geistSans.variable} ${geistMono.variable} h-full antialiased`}>
      <body className="min-h-full flex flex-col bg-bg text-ink">{children}</body>
    </html>
  );
}
