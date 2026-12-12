// Sightline toolbar (FR17-FR20, FR22). Plain JavaScript, no build step
// (NFR6). Everything renders inside the shadow root of <sightline-toolbar>,
// so the app's CSS cannot reach it and its CSS cannot reach the app. It
// talks to Sightline over its own EventSource and never touches the app's
// LiveSocket. Every callback is guarded: an error stays inside the toolbar.
(function () {
  "use strict";

  if (!window.customElements || window.customElements.get("sightline-toolbar")) return;

  // The page's CSP nonce, which Sightline.Plug put on this script (FR22):
  // used only where a browser can't take a constructable stylesheet.
  var NONCE = (document.currentScript && document.currentScript.nonce) || "";

  var CSS = [
    // The page's CSS still matches the host element (a `* { ... }` rule
    // does), and inherited properties would flow in from there. So the host
    // only places the toolbar, and .sl sets every inherited property itself.
    ":host { all: initial; position: fixed !important; left: 8px !important; bottom: 8px !important;",
    "  z-index: 2147483000 !important; display: block !important; --fg: #1f2328; --muted: #59636e; --bg: #ffffff; --bg2: #f6f8fa;",
    "  --line: #d1d9e0; --accent: #0969da; --warn-bg: #fff1c2; --warn-fg: #6e4a00;",
    "  --bad-bg: #ffebe9; --bad-fg: #a40e26; --focus: #0969da; }",
    "@media (prefers-color-scheme: dark) { :host { --fg: #e6edf3; --muted: #9198a1;",
    "  --bg: #151b23; --bg2: #212830; --line: #3d444d; --accent: #4493f8;",
    "  --warn-bg: #4b3a07; --warn-fg: #f2cc60; --bad-bg: #4c1b20; --bad-fg: #ffa198; --focus: #4493f8; } }",
    ".sl { font: 400 12px/1.45 ui-sans-serif, system-ui, -apple-system, 'Segoe UI', sans-serif;",
    "  color: var(--fg); letter-spacing: normal; word-spacing: normal; text-transform: none; text-align: left;",
    "  text-indent: 0; text-shadow: none; white-space: normal; font-style: normal; font-variant: normal;",
    "  direction: ltr; visibility: visible; cursor: auto; quotes: auto; list-style: none; }",
    "*, *::before, *::after { box-sizing: border-box; }",
    "button { font: inherit; color: inherit; cursor: pointer; }",
    "button:focus-visible, a:focus-visible, summary:focus-visible { outline: 2px solid var(--focus); outline-offset: 1px; }",
    "#bar { display: inline-flex; gap: 8px; align-items: center; padding: 4px 10px; border-radius: 999px;",
    "  background: var(--bg); border: 1px solid var(--line); box-shadow: 0 1px 3px rgba(0,0,0,.2); }",
    "#bar .name { font-weight: 600; }",
    ".badge { display: inline-block; min-width: 1.6em; padding: 0 6px; border-radius: 999px; text-align: center;",
    "  background: var(--warn-bg); color: var(--warn-fg); font-weight: 600; }",
    ".badge.zero { background: var(--bg2); color: var(--muted); }",
    "#panel { position: absolute; left: 0; bottom: 34px; width: min(760px, calc(100vw - 16px));",
    "  max-height: min(70vh, 640px); overflow: auto; background: var(--bg); border: 1px solid var(--line);",
    "  border-radius: 8px; box-shadow: 0 4px 16px rgba(0,0,0,.25); }",
    "#panel[hidden] { display: none; }",
    "header { position: sticky; top: 0; display: flex; gap: 8px; align-items: center; justify-content: space-between;",
    "  padding: 6px 10px; background: var(--bg2); border-bottom: 1px solid var(--line); }",
    "header h2 { margin: 0; font-size: 12px; }",
    "header button { background: none; border: 1px solid var(--line); border-radius: 4px; padding: 1px 8px; }",
    "ol { list-style: none; margin: 0; padding: 0; }",
    ".unit { display: grid; grid-template-columns: 1fr auto auto auto; gap: 10px; width: 100%; text-align: left;",
    "  padding: 5px 10px; background: none; border: 0; border-bottom: 1px solid var(--line); }",
    ".unit:hover { background: var(--bg2); }",
    ".unit .label { overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }",
    ".num { color: var(--muted); font-variant-numeric: tabular-nums; white-space: nowrap; }",
    ".empty { padding: 10px; color: var(--muted); }",
    "#detail { padding: 8px 10px; }",
    ".finding { margin: 0 0 6px; padding: 6px 8px; border-radius: 4px; background: var(--warn-bg); color: var(--warn-fg); }",
    ".row { border: 1px solid var(--line); border-radius: 4px; margin: 0 0 6px; }",
    ".row.n-plus-one { border-color: var(--warn-fg); }",
    ".meta { display: flex; flex-wrap: wrap; gap: 4px 12px; padding: 4px 8px; background: var(--bg2); }",
    ".count { font-weight: 700; color: var(--warn-fg); }",
    "pre { margin: 0; padding: 6px 8px; white-space: pre-wrap; word-break: break-word;",
    "  font: 11px/1.45 ui-monospace, SFMono-Regular, Menlo, Consolas, monospace; }",
    ".site { padding: 2px 8px 6px; color: var(--muted); }",
    ".site a { color: var(--accent); }",
    ".site button { background: none; border: 1px solid var(--line); border-radius: 4px; padding: 0 6px; margin-left: 6px; }",
    "details > summary { padding: 2px 8px 6px; color: var(--muted); }",
    ".finding.ignored { background: var(--bg2); color: var(--muted); }",
    ".row.n-plus-one.ignored { border-color: var(--line); }",
    ".row.n-plus-one.ignored .count { color: var(--muted); }",
    ".tag { border: 1px solid var(--line); border-radius: 4px; padding: 0 4px; color: var(--muted); }",
    ".dup { color: var(--bad-fg); background: var(--bad-bg); border-radius: 4px; padding: 0 4px; }",
    ".error { color: var(--bad-fg); }"
  ].join("\n");

  // the kinds hidden from the timeline when they ran no query
  var QUIET = { render: true, lc_update: true, handle_params: true };
  var MAX_UNITS = 200;

  // A constructable stylesheet is not inline CSS, so a Content Security
  // Policy without 'unsafe-inline' in style-src allows it (FR22). Older
  // browsers get a <style> element carrying the page's nonce.
  function adoptStyles(root) {
    if ("adoptedStyleSheets" in root && window.CSSStyleSheet &&
        "replaceSync" in window.CSSStyleSheet.prototype) {
      var sheet = new window.CSSStyleSheet();
      sheet.replaceSync(CSS);
      root.adoptedStyleSheets = [sheet];
    } else {
      var style = el("style", { text: CSS });
      if (NONCE) style.nonce = NONCE;
      root.appendChild(style);
    }
  }

  function el(tag, attrs, children) {
    var node = document.createElement(tag);
    if (attrs) {
      Object.keys(attrs).forEach(function (key) {
        if (key === "text") node.textContent = attrs[key];
        else if (key === "className") node.className = attrs[key];
        else if (attrs[key] !== null && attrs[key] !== undefined) node.setAttribute(key, attrs[key]);
      });
    }
    (children || []).forEach(function (child) {
      if (child) node.appendChild(typeof child === "string" ? document.createTextNode(child) : child);
    });
    return node;
  }

  function ms(us) {
    if (us === null || us === undefined) return "–";
    return us >= 10000 ? (us / 1000).toFixed(0) + " ms" : (us / 1000).toFixed(1) + " ms";
  }

  function plural(n, one, many) { return n + " " + (n === 1 ? one : many); }

  class SightlineToolbar extends HTMLElement {}

  // Runs `fun`, keeping any error inside the toolbar (FR22).
  SightlineToolbar.prototype.safe = function (fun) {
    try {
      return fun();
    } catch (error) {
      this.errors = (this.errors || 0) + 1;
      try {
        if (this.status) this.status.textContent = "toolbar error";
        if (window.console && console.debug) console.debug("[sightline] toolbar error", error);
      } catch (_ignored) { /* nothing more to do */ }
    }
  };

  SightlineToolbar.prototype.connectedCallback = function () {
    var self = this;
    this.safe(function () { if (!self.root) self.setup(); });
  };

  SightlineToolbar.prototype.disconnectedCallback = function () {
    var self = this;
    this.safe(function () {
      if (self.source) self.source.close();
      if (self.observer) self.observer.disconnect();
    });
  };

  SightlineToolbar.prototype.setup = function () {
    var self = this;
    this.base = this.getAttribute("data-base") || "/__sightline";
    this.page = this.getAttribute("data-page") || "";
    this.units = new Map();
    this.root = this.attachShadow({ mode: "open" });

    this.count = el("span", { id: "count", text: "0 queries" });
    this.db = el("span", { id: "db", className: "num", text: ms(0) });
    this.badge = el("span", { id: "badge", className: "badge zero", text: "0", title: "N+1 and duplicate queries" });
    this.status = el("span", { id: "status", className: "num" });
    this.bar = el("button", { id: "bar", type: "button", "aria-expanded": "false", "aria-controls": "panel",
      "aria-label": "Sightline: queries on this page" },
      [el("span", { className: "name", text: "Sightline" }), this.count, this.db, this.badge, this.status]);

    this.timeline = el("ol", { id: "timeline", "aria-label": "Units of work, newest first" });
    this.detail = el("section", { id: "detail", hidden: "", "aria-live": "polite" });
    this.heading = el("h2", { id: "title", text: "Units of work" });
    this.back = el("button", { id: "back", type: "button", hidden: "", text: "Back" });
    this.close = el("button", { id: "close", type: "button", text: "Close", "aria-label": "Close Sightline" });
    this.panel = el("div", { id: "panel", hidden: "", role: "region", "aria-labelledby": "title" },
      [el("header", null, [this.heading, el("span", null, [this.back, this.close])]), this.timeline, this.detail]);

    adoptStyles(this.root);
    this.root.appendChild(el("div", { className: "sl" }, [this.panel, this.bar]));

    this.bar.addEventListener("click", function () { self.safe(function () { self.toggle(); }); });
    this.close.addEventListener("click", function () { self.safe(function () { self.toggle(false); }); });
    this.back.addEventListener("click", function () { self.safe(function () { self.showTimeline(); }); });
    this.root.addEventListener("keydown", function (event) {
      self.safe(function () {
        if (event.key !== "Escape") return;
        if (!self.detail.hidden) self.showTimeline(); else self.toggle(false);
        event.stopPropagation();
      });
    });

    this.renderTimeline();
    this.connect();

    // LiveViews come and go (live navigation): follow the page's LiveViews
    this.sockets = this.socketIds();
    if (window.MutationObserver) {
      this.observer = new MutationObserver(function () {
        self.safe(function () {
          clearTimeout(self.rescan);
          self.rescan = setTimeout(function () {
            self.safe(function () {
              var ids = self.socketIds();
              if (ids.join(",") !== self.sockets.join(",")) {
                self.sockets = ids;
                self.connect();
              }
            });
          }, 300);
        });
      });
      this.observer.observe(document.body, { childList: true, subtree: true });
    }
  };

  SightlineToolbar.prototype.socketIds = function () {
    var nodes = document.querySelectorAll("[data-phx-session]");
    var ids = [];
    for (var i = 0; i < nodes.length; i++) if (nodes[i].id) ids.push(nodes[i].id);
    return ids.sort();
  };

  SightlineToolbar.prototype.connect = function () {
    var self = this;
    if (!window.EventSource) return;
    if (this.source) this.source.close();
    var query = "page=" + encodeURIComponent(this.page) +
      "&sockets=" + encodeURIComponent(this.socketIds().join(","));
    this.source = new EventSource(this.base + "/events?" + query);
    this.source.addEventListener("units", function (event) {
      self.safe(function () { self.receive(JSON.parse(event.data).units); });
    });
  };

  // FR17, FR18: merge changed units, refresh the bar and the timeline
  SightlineToolbar.prototype.receive = function (units) {
    var self = this;
    units.forEach(function (unit) { self.units.set(unit.id, unit); });

    if (this.units.size > MAX_UNITS) {
      var ordered = this.ordered();
      ordered.slice(MAX_UNITS).forEach(function (unit) { self.units.delete(unit.id); });
    }

    this.renderBar();
    this.renderTimeline();
    if (this.openId && !this.detail.hidden && units.some(function (u) { return u.id === self.openId; })) {
      this.showDetail(this.openId);
    }
  };

  SightlineToolbar.prototype.ordered = function () {
    return Array.from(this.units.values()).sort(function (a, b) {
      return (b.started_at || 0) - (a.started_at || 0);
    });
  };

  SightlineToolbar.prototype.renderBar = function () {
    var queries = 0, db = 0, warnings = 0;
    this.units.forEach(function (unit) {
      queries += unit.query_count;
      db += unit.db_time_us;
      warnings += unit.warnings;
    });
    this.count.textContent = plural(queries, "query", "queries");
    this.db.textContent = ms(db);
    this.badge.textContent = String(warnings);
    this.badge.className = warnings > 0 ? "badge" : "badge zero";
    this.badge.setAttribute("aria-label", plural(warnings, "warning", "warnings"));
  };

  SightlineToolbar.prototype.renderTimeline = function () {
    var self = this;
    var items = this.ordered().filter(function (unit) {
      return !(QUIET[unit.kind] && unit.query_count === 0);
    });

    var focused = this.root.activeElement;
    var focusId = focused && focused.classList.contains("unit") ? focused.getAttribute("data-id") : null;

    this.timeline.textContent = "";
    if (items.length === 0) {
      this.timeline.appendChild(el("li", { className: "empty", text: "No queries yet." }));
      return;
    }

    items.forEach(function (unit) {
      var warn = unit.warnings > 0
        ? el("span", { className: "badge", text: String(unit.warnings), "aria-label": plural(unit.warnings, "warning", "warnings") })
        : el("span", { className: "badge zero", text: "0", "aria-label": "no warnings" });
      var button = el("button", { type: "button", className: "unit", "data-id": unit.id, "data-kind": unit.kind },
        [el("span", { className: "label", text: unit.label, title: unit.label }),
         el("span", { className: "num queries", text: plural(unit.query_count, "query", "queries") }),
         el("span", { className: "num db", text: ms(unit.db_time_us) }),
         warn]);
      button.addEventListener("click", function () { self.safe(function () { self.showDetail(unit.id); }); });
      self.timeline.appendChild(el("li", null, [button]));
    });

    // new units must not take the keyboard focus away (NFR7)
    var again = focusId && this.timeline.querySelector('[data-id="' + focusId + '"]');
    if (again) again.focus();
  };

  SightlineToolbar.prototype.toggle = function (open) {
    var show = open === undefined ? this.panel.hidden : open;
    this.panel.hidden = !show;
    this.bar.setAttribute("aria-expanded", String(show));
    if (show) {
      var first = this.timeline.querySelector("button");
      (first || this.close).focus();
    } else {
      this.showTimeline();
      this.bar.focus();
    }
  };

  SightlineToolbar.prototype.showTimeline = function () {
    var focusId = this.openId;
    this.openId = null;
    this.detail.hidden = true;
    this.back.hidden = true;
    this.timeline.hidden = false;
    this.heading.textContent = "Units of work";
    var item = focusId && this.timeline.querySelector('[data-id="' + focusId + '"]');
    if (item && !this.panel.hidden) item.focus();
  };

  // FR19: one unit's queries, in order, N+1 groups collapsed
  SightlineToolbar.prototype.showDetail = function (id) {
    var self = this;
    var opening = this.openId !== id;
    this.openId = id;
    fetch(this.base + "/units/" + encodeURIComponent(id), { headers: { accept: "application/json" } })
      .then(function (response) { return response.ok ? response.json() : null; })
      .then(function (unit) {
        self.safe(function () {
          if (self.openId !== id) return;
          self.renderDetail(unit);
          if (opening) self.back.focus();
        });
      })
      .catch(function (error) { self.safe(function () { throw error; }); });
  };

  SightlineToolbar.prototype.renderDetail = function (unit) {
    var self = this;
    this.timeline.hidden = true;
    this.detail.hidden = false;
    this.back.hidden = false;
    this.detail.textContent = "";

    if (!unit) {
      this.heading.textContent = "Unit of work";
      this.detail.appendChild(el("p", { className: "empty", text: "This unit is no longer kept." }));
      return;
    }

    this.heading.textContent = unit.label;
    this.detail.appendChild(el("p", { className: "num", text:
      plural(unit.query_count, "query", "queries") + " · DB " + ms(unit.db_time_us) +
      (unit.duration_us !== null ? " · total " + ms(unit.duration_us) : "") +
      (unit.dropped_queries ? " · " + unit.dropped_queries + " not kept" : "") }));

    unit.findings.forEach(function (finding) {
      self.detail.appendChild(el("p", { className: finding.ignored ? "finding ignored" : "finding",
        "data-type": finding.type, text: (finding.ignored ? "Ignored: " : "") + finding.text }));
    });

    var list = el("ol", { className: "rows" });
    unit.rows.forEach(function (row) {
      list.appendChild(el("li", null, [row.type === "n_plus_one" ? self.groupRow(row) : self.queryRow(row)]));
    });
    this.detail.appendChild(list);
  };

  SightlineToolbar.prototype.groupRow = function (row) {
    var self = this;
    var inner = el("ol", null, row.queries.map(function (query) { return el("li", null, [self.queryRow(query)]); }));
    return el("div", { className: row.ignored ? "row n-plus-one ignored" : "row n-plus-one" }, [
      el("div", { className: "meta" }, [
        el("span", { className: "count", text: "× " + row.count }),
        el("span", { text: "N+1 on " + (row.source || "?") }),
        el("span", { className: "num", text: "DB " + ms(row.total_us) }),
        el("span", { text: "Fix: " + row.hint }),
        row.ignored ? el("span", { className: "tag", text: "ignored" }) : null
      ]),
      el("pre", { text: row.sql }),
      this.site(row.call_site),
      el("details", null, [el("summary", { text: "Show " + plural(row.kept, "query", "queries") }), inner])
    ]);
  };

  SightlineToolbar.prototype.queryRow = function (row) {
    var meta = [
      el("span", { className: "num", text: "query " + ms(row.query_us) }),
      el("span", { className: "num", text: "queue " + ms(row.queue_us) }),
      el("span", { className: "num", text: "decode " + ms(row.decode_us) }),
      el("span", { className: "num", text: row.num_rows === null ? "no rows" : plural(row.num_rows, "row", "rows") })
    ];
    if (row.duplicate) meta.push(el("span", { className: "dup", text: "duplicate × " + row.duplicate }));
    if (row.result === "error") meta.push(el("span", { className: "error", text: "error" }));
    return el("div", { className: "row query" }, [el("div", { className: "meta" }, meta), el("pre", { text: row.sql }), this.site(row.call_site)]);
  };

  // FR20: open in the editor (PLUG_EDITOR), or copy file:line
  SightlineToolbar.prototype.site = function (site) {
    var self = this;
    if (!site) return null;
    var parts = [];
    if (site.editor_url) {
      parts.push(el("a", { href: site.editor_url, className: "editor", text: site.text }));
    } else {
      parts.push(el("span", { className: "where", text: site.text }));
      if (site.copy) {
        var copy = el("button", { type: "button", className: "copy", "data-copy": site.copy, text: "Copy",
          "aria-label": "Copy " + site.copy });
        copy.addEventListener("click", function () {
          self.safe(function () {
            if (navigator.clipboard) {
              navigator.clipboard.writeText(site.copy).then(function () { copy.textContent = "Copied"; },
                function () { copy.textContent = site.copy; });
            } else {
              copy.textContent = site.copy;
            }
          });
        });
        parts.push(copy);
      }
    }
    return el("div", { className: "site" }, ["from ", ...parts]);
  };

  window.customElements.define("sightline-toolbar", SightlineToolbar);
})();
