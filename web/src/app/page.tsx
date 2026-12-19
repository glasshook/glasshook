import { Nav } from "@/components/Nav";
import { Hero } from "@/components/Hero";
import { Explainer } from "@/components/Explainer";
import { Bento } from "@/components/Bento";
import { Quickstart } from "@/components/Quickstart";

export default function Home() {
  return (
    <>
      <Nav />
      <main className="flex-1">
        <Hero />
        <Explainer />
        <Bento />
        <Quickstart />
      </main>
    </>
  );
}
