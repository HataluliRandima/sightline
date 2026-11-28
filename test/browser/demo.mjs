// Records the README's demo GIF from a running app with Sightline in dev:
//
//   node demo.mjs <app url> <output.gif>
//
// scripts/demo.sh boots the quick-start app (test/quickstart) and runs this.
// Each frame is a real screenshot; the captions at the top are the only
// thing added to the page.
import { chromium } from "playwright";
import gifenc from "gifenc";
import pngjs from "pngjs";
import { writeFileSync } from "node:fs";

const { GIFEncoder, quantize, applyPalette } = gifenc;
const { PNG } = pngjs;
const [url, output] = process.argv.slice(2);
const width = 960;
const height = 600;

const browser = await chromium.launch({ executablePath: process.env.SIGHTLINE_CHROME || undefined });
const page = await (await browser.newContext({ viewport: { width, height }, deviceScaleFactor: 1 })).newPage();
const gif = GIFEncoder();

let frames = 0;

async function frame(delay) {
  const shot = await page.screenshot({ type: "png" });
  // DEMO_FRAMES=<dir> also keeps each frame as a PNG, to check the result
  if (process.env.DEMO_FRAMES) writeFileSync(`${process.env.DEMO_FRAMES}/frame-${++frames}.png`, shot);
  const png = PNG.sync.read(shot);
  const palette = quantize(png.data, 256);
  gif.writeFrame(applyPalette(png.data, palette), png.width, png.height, { palette, delay });
}

function caption(text) {
  return page.evaluate((text) => {
    let el = document.getElementById("demo-caption");
    if (!el) {
      el = document.createElement("div");
      el.id = "demo-caption";
      el.style.cssText = "position:fixed;top:12px;left:50%;transform:translateX(-50%);z-index:10;" +
        "background:#1f2328;color:#fff;font:600 15px/1.4 system-ui,sans-serif;padding:8px 14px;border-radius:6px";
      document.body.appendChild(el);
    }
    el.textContent = text;
  }, text);
}

const toolbar = (fun) =>
  page.evaluate((source) => new Function("root", "return (" + source + ")(root)")(
    document.querySelector("sightline-toolbar").shadowRoot), fun.toString());

const waitToolbar = (fun) =>
  page.waitForFunction((source) => {
    const host = document.querySelector("sightline-toolbar");
    return host && host.shadowRoot && new Function("root", "return (" + source + ")(root)")(host.shadowRoot);
  }, fun.toString(), { timeout: 10_000 });

await page.goto(url);
await page.addStyleTag({ content: "body{font:16px/1.5 system-ui,sans-serif;margin:70px 40px} button{font-size:15px;padding:6px 12px}" });
await page.waitForFunction(() => document.querySelector("[data-phx-main].phx-connected"));
// the dead render's mount and the connected one have both arrived
await waitToolbar((root) => root.querySelectorAll('.unit[data-kind="mount"]').length === 2);

await caption("Every page gets a bar: its queries, DB time and N+1 warnings");
await frame(2600);

await toolbar((root) => root.querySelector("#bar").click());
await caption("The timeline: each request and LiveView callback");
await frame(2600);

await caption("Click a LiveView button...");
await frame(1200);
await page.click("#load-authors");
await waitToolbar((root) => root.querySelector('.unit[data-kind="handle_event"]'));
await caption("...and its event appears live, with its queries and warnings");
await frame(2800);

await toolbar((root) => root.querySelector('.unit[data-kind="handle_event"]').click());
await waitToolbar((root) => root.querySelector(".row.n-plus-one"));
await caption("The N+1 as one row: count, line of code and the fix");
await frame(4200);

await browser.close();
gif.finish();
writeFileSync(output, gif.bytes());
console.log(`wrote ${output} (${gif.bytes().length} bytes)`);
