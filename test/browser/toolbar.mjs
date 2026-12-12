// Browser checks for the toolbar, run one at a time by
// test/sightline/browser_test.exs against the fixture app on a real server:
//
//   node toolbar.mjs <check>
//
// Environment: SIGHTLINE_URL (the server), SIGHTLINE_EXPECT (JSON with the
// values to expect), SIGHTLINE_CHROME (optional path to a Chromium binary).
// Exits 0 when the check passes; prints what failed otherwise.
import { chromium } from "playwright";
import assert from "node:assert/strict";

const url = process.env.SIGHTLINE_URL;
const expect = JSON.parse(process.env.SIGHTLINE_EXPECT || "{}");
const check = process.argv[2];

// ---- helpers ---------------------------------------------------------------

async function open(browser, path, { colorScheme = "light", block = [], route = null } = {}) {
  const context = await browser.newContext({ colorScheme });
  const page = await context.newPage();
  page.pageErrors = [];
  page.on("pageerror", (error) => page.pageErrors.push(String(error)));
  for (const pattern of block) await page.route(pattern, (r) => r.abort());
  if (route) await page.route(route.pattern, route.handler);
  await page.goto(url + path);
  // joined, not only connected: LiveView ignores clicks until its view has joined
  await page.waitForFunction(() => window.liveSocket && window.liveSocket.isConnected() &&
    document.querySelector("[data-phx-main].phx-connected"), null, { timeout: 10_000 });
  return page;
}

// evaluates `fun(shadowRoot, arg)` inside the toolbar's shadow root
function inToolbar(page, fun, arg) {
  return page.evaluate(
    ([source, arg]) => {
      const root = document.querySelector("sightline-toolbar").shadowRoot;
      return new Function("root", "arg", "return (" + source + ")(root, arg)")(root, arg);
    },
    [fun.toString(), arg],
  );
}

function waitInToolbar(page, fun, arg, timeout = 5_000) {
  return page.waitForFunction(
    ([source, arg]) => {
      const host = document.querySelector("sightline-toolbar");
      if (!host || !host.shadowRoot) return false;
      return new Function("root", "arg", "return (" + source + ")(root, arg)")(host.shadowRoot, arg);
    },
    [fun.toString(), arg],
    { timeout, polling: 20 },
  );
}

const STYLE_PROPS = [
  "font-family", "font-size", "font-weight", "line-height", "color", "letter-spacing",
  "text-transform", "background-color", "padding-top", "padding-left", "margin-top", "margin-left",
  "border-top-width", "border-top-color", "display",
];
// (sizes are left out: the toolbar's depend on its text, such as the DB time;
// the app's layout is compared through its boxes)

function styles(elements) {
  return elements.map((el) => {
    if (!el) return null;
    const style = getComputedStyle(el);
    return Object.fromEntries(STYLE_PROPS.map((p) => [p, style.getPropertyValue(p)]));
  });
}

// ---- checks ----------------------------------------------------------------

const checks = {
  // FR22: under a strict, nonce-based Content Security Policy the toolbar
  // loads, is styled and gets its data, with no policy violation; without
  // the nonce the policy blocks it (so the check can fail)
  async csp(browser) {
    const watch = async (path) => {
      const context = await browser.newContext();
      const page = await context.newPage();
      page.violations = [];
      page.on("console", (msg) => {
        if (msg.type() === "error" && /Content Security Policy/i.test(msg.text())) page.violations.push(msg.text());
      });
      await page.goto(url + path);
      return page;
    };

    const page = await watch("/csp/posts");
    // Repo.all(Post) and one author lookup per post
    await waitInToolbar(page, (root) => root.querySelector("#count").textContent === "11 queries");
    const styled = await inToolbar(page, (root) => ({
      position: getComputedStyle(root.host).position,
      sheets: root.adoptedStyleSheets.length,
      inlineStyles: root.querySelectorAll("style").length,
    }));
    assert.deepEqual(styled, { position: "fixed", sheets: 1, inlineStyles: 0 });
    assert.deepEqual(page.violations, [], "no CSP violation");

    const blocked = await watch("/csp/posts?nonce=0");
    await blocked.waitForTimeout(1_000);
    const upgraded = await blocked.evaluate(() => !!document.querySelector("sightline-toolbar").shadowRoot);
    assert.equal(upgraded, false, "without the nonce the policy blocks the toolbar's script");
    assert.ok(blocked.violations.some((v) => /script/i.test(v)), "a script-src violation is reported");
  },

  // FR17: a collapsed bar with the page's query count, DB time and warnings
  async bar(browser) {
    const page = await open(browser, "/posts");
    // dead mount (1) + connected mount (MOUNT + P1's 10); one N+1 (P1)
    await waitInToolbar(page, (root) => root.querySelector("#count").textContent === "12 queries");
    const bar = await inToolbar(page, (root) => ({
      count: root.querySelector("#count").textContent,
      db: root.querySelector("#db").textContent,
      badge: root.querySelector("#badge").textContent,
      expanded: root.querySelector("#bar").getAttribute("aria-expanded"),
      panelHidden: root.querySelector("#panel").hidden,
    }));
    assert.equal(bar.count, "12 queries");
    assert.match(bar.db, /^\d+(\.\d)? ms$/);
    assert.equal(bar.badge, "1");
    assert.equal(bar.expanded, "false");
    assert.equal(bar.panelHidden, true, "the bar starts collapsed");
  },

  // FR18: a new LiveView event appears within 1 second, without a reload
  async timeline(browser) {
    const page = await open(browser, "/posts");
    await waitInToolbar(page, (root) => root.querySelector("#count").textContent === "12 queries");
    await page.evaluate(() => document.querySelector("sightline-toolbar").shadowRoot.querySelector("#bar").click());
    const navigations = [];
    page.on("framenavigated", (frame) => navigations.push(frame.url()));

    const started = Date.now();
    await page.click("#load-authors");
    await waitInToolbar(page, (root) =>
      [...root.querySelectorAll(".unit")].some((u) => u.textContent.includes('handle_event "load_authors"')),
      null, 1_000);
    const elapsed = Date.now() - started;

    const unit = await inToolbar(page, (root) => {
      const u = [...root.querySelectorAll(".unit")].find((u) => u.textContent.includes("load_authors"));
      return { label: u.querySelector(".label").textContent, queries: u.querySelector(".queries").textContent,
               db: u.querySelector(".db").textContent, warnings: u.querySelector(".badge").textContent };
    });
    assert.ok(elapsed < 1_000, `appeared after ${elapsed} ms`);
    assert.deepEqual(navigations, [], "no page reload");
    assert.equal(unit.label, 'Fixture.PostsLive handle_event "load_authors"');
    assert.equal(unit.queries, "10 queries");
    assert.match(unit.db, /ms$/);
    assert.equal(unit.warnings, "1");
    console.log(`appeared after ${elapsed} ms`);
  },

  // FR19: the unit's queries in order, the N+1 collapsed into one row "× 10"
  async detail(browser) {
    const page = await open(browser, "/posts");
    await page.click("#load-authors");
    await inToolbar(page, (root) => root.querySelector("#bar").click());
    await waitInToolbar(page, (root) => root.querySelector('.unit[data-kind="handle_event"]'));
    await inToolbar(page, (root) => root.querySelector('.unit[data-kind="handle_event"]').click());
    await waitInToolbar(page, (root) => root.querySelector(".row.n-plus-one"));

    const detail = await inToolbar(page, (root) => ({
      title: root.querySelector("#title").textContent,
      groups: root.querySelectorAll(".rows > li > .row.n-plus-one").length,
      count: root.querySelector(".row.n-plus-one .count").textContent,
      sql: root.querySelector(".row.n-plus-one pre").textContent,
      site: root.querySelector(".row.n-plus-one .site").textContent,
      hidden: root.querySelectorAll(".row.n-plus-one details .row.query").length,
      timings: root.querySelector(".row.n-plus-one details .row.query .meta").textContent,
      finding: root.querySelector(".finding").textContent,
    }));
    assert.equal(detail.title, 'Fixture.PostsLive handle_event "load_authors"');
    assert.equal(detail.groups, 1, "the ten lookups are one row");
    assert.equal(detail.count, "× 10");
    assert.match(detail.sql, /\nFROM ["`]authors["`]/, "formatted SQL");
    assert.ok(detail.site.includes(`${expect.file}:${expect.p2_line}`), detail.site);
    assert.equal(detail.hidden, 10, "the collapsed queries can be shown");
    assert.match(detail.timings, /query .*ms.*queue .*decode .*1 row/);
    assert.match(detail.finding, /N\+1 query: 10 queries/);
  },

  // FR20, with PLUG_EDITOR set on the server: call sites are editor links
  async editor_link(browser) {
    const page = await open(browser, "/posts");
    await page.click("#load-authors");
    await inToolbar(page, (root) => root.querySelector("#bar").click());
    await waitInToolbar(page, (root) => root.querySelector('.unit[data-kind="handle_event"]'));
    await inToolbar(page, (root) => root.querySelector('.unit[data-kind="handle_event"]').click());
    await waitInToolbar(page, (root) => root.querySelector(".row.n-plus-one a.editor"));
    const href = await inToolbar(page, (root) => root.querySelector(".row.n-plus-one a.editor").getAttribute("href"));
    assert.equal(href, `vscode://file/${expect.abs_file}:${expect.p2_line}`);
  },

  // FR20, without PLUG_EDITOR: the file and line can be copied
  async copy_site(browser) {
    const page = await open(browser, "/posts");
    await page.context().grantPermissions(["clipboard-read", "clipboard-write"], { origin: url });
    await page.click("#load-authors");
    await inToolbar(page, (root) => root.querySelector("#bar").click());
    await waitInToolbar(page, (root) => root.querySelector('.unit[data-kind="handle_event"]'));
    await inToolbar(page, (root) => root.querySelector('.unit[data-kind="handle_event"]').click());
    await waitInToolbar(page, (root) => root.querySelector(".row.n-plus-one button.copy"));
    const noLink = await inToolbar(page, (root) => root.querySelector(".row.n-plus-one a.editor") === null);
    assert.ok(noLink, "no editor link without PLUG_EDITOR");
    await inToolbar(page, (root) => root.querySelector(".row.n-plus-one button.copy").click());
    await waitInToolbar(page, (root) => root.querySelector(".row.n-plus-one button.copy").textContent === "Copied");
    const copied = await page.evaluate(() => navigator.clipboard.readText());
    assert.equal(copied, `${expect.file}:${expect.p2_line}`);
  },

  // FR22: the app's CSS does not change the toolbar
  async app_css_isolated(browser) {
    const probe = async (path) => {
      const page = await open(browser, path);
      await page.click("#load-authors");
      await inToolbar(page, (root) => root.querySelector("#bar").click());
      await waitInToolbar(page, (root) => root.querySelector('.unit[data-kind="handle_event"]'));
      await inToolbar(page, (root) => root.querySelector('.unit[data-kind="handle_event"]').click());
      await waitInToolbar(page, (root) => root.querySelector(".row.n-plus-one pre"));
      const toolbar = await page.evaluate(([props, source]) => {
        const root = document.querySelector("sightline-toolbar").shadowRoot;
        const pick = (s) => root.querySelector(s);
        return new Function("return " + source)()([pick("#bar"), pick("#count"), pick("#badge"), pick("#title"),
          pick(".row.n-plus-one pre"), pick(".row.n-plus-one .meta"), pick("#back")]);
      }, [STYLE_PROPS, styles.toString().replace("STYLE_PROPS", JSON.stringify(STYLE_PROPS))]);
      const app = await page.evaluate(() => getComputedStyle(document.querySelector("#load-authors")).backgroundColor);
      return { toolbar, app };
    };

    const plain = await probe("/posts");
    const hostile = await probe("/hostile/posts");
    assert.equal(hostile.app, "rgb(0, 255, 0)", "the hostile CSS does restyle the app");
    assert.notEqual(plain.app, hostile.app);
    assert.deepEqual(hostile.toolbar, plain.toolbar, "the toolbar looks the same under the hostile CSS");
  },

  // FR22: the toolbar's CSS does not change the app
  async toolbar_css_isolated(browser) {
    const probe = async (block) => {
      const page = await open(browser, "/posts", { block });
      await page.waitForTimeout(300);
      return page.evaluate(([props, source]) => {
        const elements = [document.documentElement, document.body, document.querySelector("#posts"),
          document.querySelector("#load-authors"), document.querySelector("#post-1"), document.querySelector("#result")];
        return {
          styles: new Function("return " + source)()(elements),
          boxes: elements.map((e) => JSON.stringify(e.getBoundingClientRect())),
          sheets: [...document.styleSheets].map((s) => s.href || s.ownerNode.outerHTML.length),
        };
      }, [STYLE_PROPS, styles.toString().replace("STYLE_PROPS", JSON.stringify(STYLE_PROPS))]);
    };

    const without = await probe(["**/__sightline/**"]);
    const withToolbar = await probe([]);
    assert.deepEqual(withToolbar.styles, without.styles, "app styles unchanged");
    assert.deepEqual(withToolbar.boxes, without.boxes, "app layout unchanged");
    assert.deepEqual(withToolbar.sheets, without.sheets, "no stylesheet added to the page");
  },

  // FR22: a toolbar JavaScript error does not affect the app's LiveSocket
  async js_errors_isolated(browser) {
    // a toolbar script that throws when it loads and later, from a timer
    const broken = await open(browser, "/posts", {
      route: {
        pattern: "**/__sightline/toolbar.js*",
        handler: (r) => r.fulfill({ contentType: "text/javascript",
          body: "setTimeout(function () { throw new Error('toolbar timer'); }, 0); throw new Error('toolbar load');" }),
      },
    });
    await broken.click("#load-authors");
    await broken.waitForFunction(() => document.querySelector("#result").textContent === "10");
    assert.ok(broken.pageErrors.length >= 1, "the broken script did throw");
    assert.ok(await broken.evaluate(() => window.liveSocket.isConnected()));

    // garbage on the toolbar's stream: the toolbar catches it, the app goes on
    const garbled = await open(browser, "/posts", {
      route: {
        pattern: "**/__sightline/events*",
        handler: (r) => r.fulfill({ status: 200, contentType: "text/event-stream",
          body: "event: units\ndata: {not json\n\nevent: units\ndata: {\"units\": [{\"id\": 1}]}\n\n" }),
      },
    });
    await waitInToolbar(garbled, (root) => root.querySelector("#status").textContent === "toolbar error");
    await garbled.click("#load-authors");
    await garbled.waitForFunction(() => document.querySelector("#result").textContent === "10");
    assert.deepEqual(garbled.pageErrors, [], "the toolbar's own errors stay inside it");
    assert.ok(await garbled.evaluate(() => window.liveSocket.isConnected()));
  },

  // FR1: the quick-start app (test/quickstart), set up with the README's two
  // lines only: the toolbar shows the page and its LiveView's events
  async quickstart(browser) {
    const page = await open(browser, "/");
    // dead mount and connected mount: 1 + 5 queries each, one N+1 each
    try {
      await waitInToolbar(page, (root) => root.querySelector("#count").textContent === "12 queries", null, 10_000);
    } catch (error) {
      const state = await page.evaluate(() => {
        const host = document.querySelector("sightline-toolbar");
        return host ? { bar: host.shadowRoot.querySelector("#bar").textContent,
          units: host.units && [...host.units.values()].map((u) => [u.kind, u.connected, u.query_count]) } : "no toolbar";
      });
      throw new Error("bar never showed 12 queries: " + JSON.stringify(state));
    }
    assert.equal(await inToolbar(page, (root) => root.querySelector("#badge").textContent), "2");

    await page.click("#load-authors");
    await inToolbar(page, (root) => root.querySelector("#bar").click());
    await waitInToolbar(page, (root) =>
      [...root.querySelectorAll(".unit")].some((u) => u.textContent.includes('QuickstartWeb.PostsLive handle_event "reload"')));
    await inToolbar(page, (root) => root.querySelector('.unit[data-kind="handle_event"]').click());
    await waitInToolbar(page, (root) => root.querySelector(".row.n-plus-one"));
    const row = await inToolbar(page, (root) => ({
      count: root.querySelector(".row.n-plus-one .count").textContent,
      site: root.querySelector(".row.n-plus-one .site").textContent,
      hint: root.querySelector(".row.n-plus-one .meta").textContent,
    }));
    assert.equal(row.count, "× 5");
    assert.ok(row.site.includes(expect.file + ":"), row.site);
    assert.ok(row.hint.includes("preload(:comments) on Quickstart.Post"), row.hint);
  },

  // NFR7: everything works from the keyboard
  async keyboard(browser) {
    const page = await open(browser, "/posts");
    await page.click("#load-authors");
    await waitInToolbar(page, (root) => root.querySelector("#count").textContent === "22 queries");

    // Tab reaches the bar after the page's own controls
    let onBar = false;
    for (let i = 0; i < 20 && !onBar; i++) {
      await page.keyboard.press("Tab");
      onBar = await page.evaluate(() => {
        const host = document.querySelector("sightline-toolbar");
        return document.activeElement === host && host.shadowRoot.activeElement?.id === "bar";
      });
    }
    assert.ok(onBar, "Tab reaches the bar");

    const focused = () => inToolbar(page, (root) => {
      const a = root.activeElement;
      return a ? (a.id || a.className) + (a.dataset.kind ? ":" + a.dataset.kind : "") : null;
    });

    await page.keyboard.press("Enter");
    assert.equal(await inToolbar(page, (root) => root.querySelector("#bar").getAttribute("aria-expanded")), "true");
    assert.equal(await focused(), "unit:handle_event", "the newest unit has the focus");

    await page.keyboard.press("Enter");
    await waitInToolbar(page, (root) => !root.querySelector("#detail").hidden && root.querySelector(".row"));
    assert.equal(await focused(), "back");

    await page.keyboard.press("Escape");
    assert.equal(await inToolbar(page, (root) => root.querySelector("#detail").hidden), true);
    assert.equal(await focused(), "unit:handle_event", "back to the unit it opened");

    await page.keyboard.press("Escape");
    assert.equal(await inToolbar(page, (root) => root.querySelector("#panel").hidden), true);
    assert.equal(await focused(), "bar");
  },

  // NFR7: readable in light and dark themes (WCAG AA contrast, 4.5:1)
  async themes(browser) {
    const read = async (colorScheme) => {
      const page = await open(browser, "/posts", { colorScheme });
      await page.click("#load-authors");
      await inToolbar(page, (root) => root.querySelector("#bar").click());
      await waitInToolbar(page, (root) => root.querySelector('.unit[data-kind="handle_event"]'));
      return inToolbar(page, (root) => {
        const pairs = [["#bar", "#bar"], ["#count", "#bar"], [".unit .label", "#panel"], [".unit .num", "#panel"],
          ["#title", "header"], [".badge:not(.zero)", ".badge:not(.zero)"]];
        return pairs.map(([fg, bg]) => [fg, getComputedStyle(root.querySelector(fg)).color,
          getComputedStyle(root.querySelector(bg)).backgroundColor]);
      });
    };

    const rgb = (text) => text.match(/\d+(\.\d+)?/g).slice(0, 3).map(Number);
    const luminance = (c) => {
      const [r, g, b] = rgb(c).map((v) => { v /= 255; return v <= 0.03928 ? v / 12.92 : ((v + 0.055) / 1.055) ** 2.4; });
      return 0.2126 * r + 0.7152 * g + 0.0722 * b;
    };
    const contrast = (a, b) => { const [x, y] = [luminance(a), luminance(b)].sort((p, q) => q - p); return (x + 0.05) / (y + 0.05); };

    const light = await read("light");
    const dark = await read("dark");
    assert.notDeepEqual(light, dark, "the dark theme differs");
    for (const [name, rows] of [["light", light], ["dark", dark]]) {
      for (const [selector, fg, bg] of rows) {
        const ratio = contrast(fg, bg);
        assert.ok(ratio >= 4.5, `${name} ${selector}: contrast ${ratio.toFixed(2)} (${fg} on ${bg})`);
      }
    }
  },
};

// ---- main ------------------------------------------------------------------

if (!checks[check]) {
  console.error(`unknown check ${check}; known: ${Object.keys(checks).join(", ")}`);
  process.exit(2);
}

const browser = await chromium.launch({ executablePath: process.env.SIGHTLINE_CHROME || undefined });
try {
  await checks[check](browser);
  console.log(`ok ${check}`);
} catch (error) {
  console.error(`FAILED ${check}:`, error && error.stack ? error.stack : error);
  process.exitCode = 1;
} finally {
  await browser.close();
}
