/* Marlia Disk Analyzer — landing interactions
   One orchestrated moment: the disk map "scans" on load. Everything else
   moves only in response to the visitor. */

(() => {
  "use strict";

  const reduceMotion = matchMedia("(prefers-reduced-motion: reduce)").matches;
  const SVG_NS = "http://www.w3.org/2000/svg";
  const $ = (id) => document.getElementById(id);

  /* ---------- Theme ---------- */

  const root = document.documentElement;
  const themeBtn = $("themeToggle");
  const currentTheme = () =>
    root.dataset.theme || (matchMedia("(prefers-color-scheme: light)").matches ? "light" : "dark");
  const syncTheme = () => {
    const t = currentTheme();
    themeBtn.setAttribute("aria-label", t === "dark" ? "Switch to light theme" : "Switch to dark theme");
    root.dataset.theme = t;
  };
  syncTheme();
  themeBtn.addEventListener("click", () => {
    const next = currentTheme() === "dark" ? "light" : "dark";
    root.dataset.theme = next;
    try { localStorage.setItem("marlia-theme", next); } catch (e) {}
    syncTheme();
  });

  /* ---------- Nav background on scroll ---------- */

  const nav = $("nav");
  const onScroll = () => nav.classList.toggle("is-scrolled", scrollY > 8);
  addEventListener("scroll", onScroll, { passive: true });
  onScroll();

  /* ---------- Formatting ---------- */

  const nf = new Intl.NumberFormat("en-US");
  const nf2 = new Intl.NumberFormat("en-US", { maximumFractionDigits: 2 });
  const nf1 = new Intl.NumberFormat("en-US", { maximumFractionDigits: 1 });
  const fmt = (gb) => {
    if (gb >= 1) return `${nf2.format(gb)} GB`;
    if (gb * 1000 >= 1) return `${nf1.format(gb * 1000)} MB`;
    return `${nf1.format(Math.max(gb * 1e6, 1))} KB`;
  };

  /* ---------- Categories (used by the inspector and the Categories panel) ---------- */

  const CAT = {
    apps:    { color: "var(--c-apps)",    label: "Applications" },
    dev:     { color: "var(--c-dev)",     label: "Developer Files" },
    video:   { color: "var(--c-video)",   label: "Videos" },
    image:   { color: "var(--c-image)",   label: "Images" },
    audio:   { color: "var(--c-audio)",   label: "Audio" },
    docs:    { color: "var(--c-docs)",    label: "Documents" },
    archive: { color: "var(--c-archive)", label: "Archives" },
    system:  { color: "var(--c-system)",  label: "System Data" },
    other:   { color: "var(--c-other)",   label: "Other" },
  };

  /* ---------- Demo tree (illustrative) ----------
     Top two levels are hand-written; deeper levels are generated with a seeded
     RNG so the outer rings get the fine-grained texture of a real disk. */

  let seed = 20261206;
  const rnd = () => {
    seed |= 0; seed = (seed + 0x6d2b79f5) | 0;
    let t = Math.imul(seed ^ (seed >>> 15), 1 | seed);
    t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t;
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };
  const pick = (arr) => arr[Math.floor(rnd() * arr.length)];

  const d = (name, cat, v) => (Array.isArray(v) ? { name, cat, children: v } : { name, cat, size: v });
  const tree = d("/", "other", [
    d("Users", "docs", [
      d("demo", "docs", [
        d("Library", "dev", 24.1), d("Pictures", "image", 18.9), d("Movies", "video", 9.8),
        d("Developer", "dev", 8.2), d("Downloads", "archive", 5.6), d("Documents", "docs", 2.1),
        d("Music", "audio", 0.7),
      ]),
      d("Shared", "other", 0.8),
    ]),
    d("System", "system", [
      d("Library", "system", 38.2), d("Applications", "apps", 11.3), d("Cryptexes", "system", 4.1),
      d("iOSSupport", "system", 2.05), d("DriverKit", "system", 0.4),
    ]),
    d("Applications", "apps", [
      d("Xcode.app", "dev", 11.9), d("Logic Pro.app", "apps", 3.1), d("Final Cut Pro.app", "apps", 2.9),
      d("GarageBand.app", "apps", 1.2), d("Keynote.app", "apps", 0.36),
    ]),
    d("private", "system", [d("var", "system", 5.62), d("etc", "system", 0.19)]),
    d("opt", "dev", [d("homebrew", "dev", 2.47)]),
    d("Library", "system", [d("Application Support", "other", 0.9), d("Frameworks", "system", 0.4), d("Fonts", "other", 0.32)]),
    d("usr", "system", [d("local", "dev", 0.7), d("share", "system", 0.33)]),
    d("bin", "system", 0.0063),
    d("sbin", "system", 0.0027),
  ]);

  const POOL = {
    dev: ["DerivedData", "Build", "Products", "Intermediates.noindex", "Index.noindex", "SourcePackages", "node_modules", "Frameworks", "Toolchains", "Platforms", "SDKs", "Cellar", "lib", "include", "Caches", "Simulators", "Archives", "Logs"],
    video: ["Final Cut Library.fcpbundle", "Render Files", "Original Media", "Proxy Media", "Screen Recordings", "Exports", "Clips", "Transcoded Media"],
    image: ["Photos Library.photoslibrary", "originals", "resources", "derivatives", "Screenshots", "Wallpapers", "Exports", "scopes"],
    audio: ["Logic", "Samples", "Loops", "Bounces", "Music", "Media"],
    docs: ["Projects", "Archive", "Invoices", "Scans", "Notes", "Shared", "Work", "Personal"],
    archive: ["Installers", "Archives", "Disk Images", "Backups", "Old Mac", "Software"],
    apps: ["Contents", "Resources", "Frameworks", "PlugIns", "Library", "SharedSupport", "Helpers", "MacOS"],
    system: ["Frameworks", "PrivateFrameworks", "Caches", "Extensions", "Components", "CoreServices", "Assets", "vm", "folders", "db", "log", "Speech", "Fonts", "Updates"],
    other: ["Caches", "Containers", "Application Support", "Logs", "Data", "Metadata", "Saved State", "Group Containers"],
  };
  const EXT = { dev: "o", video: "mov", image: "heic", audio: "caf", docs: "pdf", archive: "dmg", apps: "dylib", system: "dat", other: "db" };
  const MAX_DEPTH = 6;
  const ITEMS_PER_GB = 13400;

  function grow(node, depth) {
    if (node.children || depth >= MAX_DEPTH || node.size < 0.03 || node.file) return;
    const k = 3 + Math.floor(rnd() * 6);
    const w = Array.from({ length: k }, () => Math.pow(rnd(), 2.3) + 0.015);
    const sum = w.reduce((a, b) => a + b, 0);
    const used = new Set();
    node.children = w.map((wi) => {
      const gray = !node.gray && depth >= 2 && rnd() < 0.07;
      const cat = gray ? "other" : node.cat;
      const isFile = depth >= 3 && rnd() < 0.28;
      let name = pick(POOL[cat]);
      for (let i = 0; used.has(name) && i < 6; i++) name = pick(POOL[cat]);
      if (used.has(name)) name = `${name} ${used.size + 1}`;
      used.add(name);
      if (isFile) name = `${name.replace(/\..*$/, "")}.${EXT[cat]}`;
      return { name, cat, gray: gray || node.gray, file: isFile, size: (node.size * wi) / sum };
    });
  }

  // Grow, aggregate, index
  const all = [];
  (function prep(node, depth, parent) {
    node.depth = depth;
    node.parent = parent;
    node.id = all.length;
    all.push(node);
    if (!node.children) grow(node, depth);
    if (node.children) {
      node.children.forEach((c) => { if (!c.cat) c.cat = node.cat; if (node.gray) c.gray = true; prep(c, depth + 1, node); });
      node.children.sort((a, b) => b.size - a.size);
      node.size = node.children.reduce((s, c) => s + c.size, 0);
      node.items = node.children.reduce((s, c) => s + c.items, 0) + node.children.length;
      node.logical = node.children.reduce((s, c) => s + c.logical, 0);
    } else {
      node.items = node.file ? 1 : Math.max(1, Math.round(node.size * ITEMS_PER_GB * (0.6 + rnd() * 0.8)));
      node.logical = node.size * (1 + rnd() * 0.18);
    }
  })(tree, 0, null);

  const pathOf = (node) => {
    const parts = [];
    for (let p = node; p && p.parent; p = p.parent) parts.unshift(p.name);
    return "/" + parts.join("/");
  };
  const isWithin = (node, target) => {
    for (let p = node; p; p = p.parent) if (p === target) return true;
    return false;
  };

  /* ---------- Branch colours, as in the app ---------- */

  const BRANCH = {
    Users: "#8db04c", System: "#3d50ae", Applications: "#a23ba0", private: "#b5465b",
    opt: "#c4893f", Library: "#3e979c", usr: "#7f7f86", bin: "#7f7f86", sbin: "#7f7f86",
  };
  const GRAY = "#808084";
  const hexToRgb = (h) => [1, 3, 5].map((i) => parseInt(h.slice(i, i + 2), 16));
  const lighten = (hex, a) => {
    const [r, g, b] = hexToRgb(hex).map((c) => Math.round(c + (255 - c) * a));
    return `rgb(${r},${g},${b})`;
  };
  all.forEach((n) => {
    if (n.depth === 0) return;
    let top = n; while (top.depth > 1) top = top.parent;
    const base = n.gray ? GRAY : BRANCH[top.name] || GRAY;
    n.color = lighten(base, Math.min(0.62, (n.depth - 1) * 0.11));
  });

  /* ---------- Shared hover state ---------- */

  const viz = $("viz");
  const topList = $("topList");
  let hot = null;
  let view = "sunburst";
  let scanProgress = 0;

  function setHot(node) {
    hot = node;
    if (view === "sunburst") paintSunburstHot(node); else paintTreemapHot(node);
    topList.querySelectorAll("li").forEach((li) => {
      li.classList.toggle("is-hot", !!node && isWithin(node, all[+li.dataset.id]));
    });
    renderInspector(node || tree);
  }

  /* ---------- Inspector ---------- */

  const PROTECTED = /^(Keychains|Mail|Messages|Containers|Group Containers|Preferences|Photos Library\.photoslibrary)$/;
  function renderInspector(node) {
    $("inName").textContent = node.depth === 0 ? "/" : node.name;
    $("inKind").textContent = node.file ? "File" : node.name.endsWith(".app") ? "Application" : "Folder";
    $("inDisk").textContent = fmt(node.size);
    $("inLogical").textContent = fmt(node.logical);
    $("inItems").textContent = nf.format(node.items);
    $("inCat").textContent = node.depth === 0 ? "Other" : CAT[node.cat].label;
    $("inLoc").textContent = node.depth === 0 ? "/" : pathOf(node.parent);
    const path = pathOf(node);
    let deletable = path.startsWith("/Users/demo/") && node.depth >= 4;
    for (let p = node; p && deletable; p = p.parent) if (PROTECTED.test(p.name)) deletable = false;
    $("inTrash").classList.toggle("is-disabled", !deletable);
  }

  /* ---------- Sunburst ---------- */

  const HOLE = 66, RING = 36, RINGS = MAX_DEPTH - 1;
  const TAU = Math.PI * 2;
  const MIN_ANGLE = (0.35 * Math.PI) / 180; // same cut-off as the app

  (function layout(node, a0, a1) {
    node.a0 = a0; node.a1 = a1;
    if (!node.children) return;
    let a = a0;
    node.children.forEach((c) => {
      const span = ((a1 - a0) * c.size) / node.size;
      layout(c, a, a + span);
      a += span;
    });
  })(tree, 0, TAU);

  function arcPath(r0, r1, a0, a1) {
    const s = a0 - Math.PI / 2, e = a1 - Math.PI / 2;
    const large = e - s > Math.PI ? 1 : 0;
    const p = (r, a) => `${(r * Math.cos(a)).toFixed(2)} ${(r * Math.sin(a)).toFixed(2)}`;
    if (a1 - a0 >= TAU - 1e-6) {
      // full ring: two half arcs
      const m = s + Math.PI;
      return `M${p(r1, s)}A${r1} ${r1} 0 1 1 ${p(r1, m)}A${r1} ${r1} 0 1 1 ${p(r1, s)}M${p(r0, s)}A${r0} ${r0} 0 1 0 ${p(r0, m)}A${r0} ${r0} 0 1 0 ${p(r0, s)}Z`;
    }
    return `M${p(r1, s)}A${r1} ${r1} 0 ${large} 1 ${p(r1, e)}L${p(r0, e)}A${r0} ${r0} 0 ${large} 0 ${p(r0, s)}Z`;
  }

  let sbSvg = null, sbPaths = [], sweepLine, cName, cSize, cMeta;
  const VB = HOLE + RING * RINGS + 6;

  function buildSunburst() {
    tmSvg = null;
    viz.innerHTML = "";
    sbSvg = document.createElementNS(SVG_NS, "svg");
    sbSvg.id = "sunburst";
    sbSvg.setAttribute("viewBox", `${-VB} ${-VB} ${VB * 2} ${VB * 2}`);
    sbSvg.setAttribute("role", "img");
    sbSvg.setAttribute("aria-label", `Sunburst disk map of Macintosh HD: ${fmt(tree.size)}, ${nf.format(tree.items)} files`);

    sbPaths = [];
    all.forEach((node) => {
      if (node.depth === 0 || node.depth > RINGS || node.a1 - node.a0 < MIN_ANGLE) return;
      const path = document.createElementNS(SVG_NS, "path");
      path.setAttribute("fill", node.color);
      path.addEventListener("pointerenter", () => setHot(node));
      path.addEventListener("pointerleave", () => setHot(null));
      sbSvg.appendChild(path);
      sbPaths.push({ node, path });
    });

    sweepLine = document.createElementNS(SVG_NS, "line");
    sweepLine.setAttribute("class", "sweep-line");
    sweepLine.setAttribute("x1", 0); sweepLine.setAttribute("y1", 0);
    sbSvg.appendChild(sweepLine);

    const g = document.createElementNS(SVG_NS, "g");
    g.setAttribute("class", "sb-center");
    g.innerHTML =
      `<circle class="sb-hole" r="${HOLE - 2}"></circle>` +
      '<text class="name" text-anchor="middle" y="-14"></text>' +
      '<text class="size" text-anchor="middle" y="9"></text>' +
      '<text class="meta" text-anchor="middle" y="27"></text>';
    sbSvg.appendChild(g);
    [cName, cSize, cMeta] = g.querySelectorAll("text");

    viz.appendChild(sbSvg);
    drawSunburst(scanProgress);
    paintSunburstHot(hot);
  }

  function drawSunburst(t) {
    if (!sbSvg) return;
    const limit = t * TAU;
    sbPaths.forEach(({ node, path }) => {
      const r0 = HOLE + RING * (node.depth - 1), r1 = r0 + RING;
      const a1 = Math.min(node.a1, limit);
      path.setAttribute("d", a1 > node.a0 ? arcPath(r0, r1, node.a0, a1) : "");
    });
    const scanning = t > 0 && t < 1;
    sweepLine.style.display = scanning ? "" : "none";
    if (scanning) {
      const a = limit - Math.PI / 2, r = VB - 4;
      sweepLine.setAttribute("x2", (r * Math.cos(a)).toFixed(2));
      sweepLine.setAttribute("y2", (r * Math.sin(a)).toFixed(2));
    }
    if (!hot) setCenter(null, t);
  }

  function setCenter(node, t = 1) {
    if (!cName) return;
    const n = node || tree;
    const name = n.depth === 0 ? "/" : n.name;
    cName.textContent = name.length > 18 ? name.slice(0, 17) + "…" : name;
    cSize.textContent = fmt(n.size * (node ? 1 : t));
    cMeta.textContent = n.file ? "file" : `${nf.format(Math.round(n.items * (node ? 1 : t)))} files`;
  }

  function paintSunburstHot(node) {
    if (!sbSvg) return;
    sbSvg.classList.toggle("has-focus", !!node);
    sbPaths.forEach(({ node: nd, path }) => path.classList.toggle("is-hot", !!node && isWithin(nd, node)));
    setCenter(node, scanProgress);
  }

  /* ---------- Treemap (squarified, three levels) ---------- */

  function squarify(items, x, y, w, h) {
    const out = [];
    if (w <= 0 || h <= 0) return out;
    const total = items.reduce((s, i) => s + i.size, 0);
    const scale = (w * h) / total;
    let rest = items.map((i) => ({ item: i, area: i.size * scale }));
    while (rest.length) {
      const short = Math.min(w, h);
      let row = [rest[0]], best = worst(row, short), k = 1;
      while (k < rest.length) {
        const next = row.concat(rest[k]);
        const wv = worst(next, short);
        if (wv > best) break;
        row = next; best = wv; k++;
      }
      const sum = row.reduce((s, r) => s + r.area, 0);
      const thick = sum / short;
      let off = 0;
      row.forEach((r) => {
        const len = r.area / thick;
        if (w >= h) out.push({ item: r.item, x, y: y + off, w: thick, h: len });
        else out.push({ item: r.item, x: x + off, y, w: len, h: thick });
        off += len;
      });
      if (w >= h) { x += thick; w -= thick; } else { y += thick; h -= thick; }
      rest = rest.slice(k);
    }
    return out;
  }
  function worst(row, short) {
    const s = row.reduce((a, r) => a + r.area, 0);
    const mx = Math.max(...row.map((r) => r.area)), mn = Math.min(...row.map((r) => r.area));
    return Math.max((short * short * mx) / (s * s), (s * s) / (short * short * mn));
  }

  let tmSvg = null, tmRects = [];
  function buildTreemap() {
    sbSvg = null;
    viz.innerHTML = "";
    const W = Math.max(280, viz.clientWidth - 44);
    const H = Math.round(Math.max(300, Math.min(500, W * 0.82)));
    tmSvg = document.createElementNS(SVG_NS, "svg");
    tmSvg.setAttribute("class", "treemap");
    tmSvg.setAttribute("viewBox", `0 0 ${W} ${H}`);
    tmSvg.setAttribute("role", "img");
    tmSvg.setAttribute("aria-label", `Treemap disk map of Macintosh HD: ${fmt(tree.size)}`);
    tmRects = [];
    const visible = (arr) => arr.filter((c) => c.size > 0);
    squarify(visible(tree.children), 0, 0, W, H).forEach((top) => {
      const mids = top.item.children ? squarify(visible(top.item.children), top.x + 1.5, top.y + 1.5, top.w - 3, top.h - 3) : [top];
      mids.forEach((mid) => {
        const kids = mid.item.children && mid.w * mid.h > 900
          ? squarify(visible(mid.item.children), mid.x + 1, mid.y + 1, mid.w - 2, mid.h - 2)
          : [mid];
        kids.forEach((r) => {
          const rect = document.createElementNS(SVG_NS, "rect");
          rect.setAttribute("x", r.x.toFixed(1)); rect.setAttribute("y", r.y.toFixed(1));
          rect.setAttribute("width", Math.max(0, r.w).toFixed(1)); rect.setAttribute("height", Math.max(0, r.h).toFixed(1));
          rect.setAttribute("fill", r.item.color);
          rect.addEventListener("pointerenter", () => setHot(r.item));
          rect.addEventListener("pointerleave", () => setHot(null));
          tmSvg.appendChild(rect);
          tmRects.push({ node: r.item, rect });
          if (r.w > 78 && r.h > 40) {
            const maxChars = Math.floor((r.w - 14) / 6.2);
            const t1 = document.createElementNS(SVG_NS, "text");
            t1.setAttribute("x", r.x + 8); t1.setAttribute("y", r.y + 18);
            t1.textContent = r.item.name.length > maxChars ? r.item.name.slice(0, maxChars - 1) + "…" : r.item.name;
            const t2 = document.createElementNS(SVG_NS, "text");
            t2.setAttribute("class", "sz");
            t2.setAttribute("x", r.x + 8); t2.setAttribute("y", r.y + 33);
            t2.textContent = fmt(r.item.size);
            tmSvg.append(t1, t2);
          }
        });
      });
    });
    viz.appendChild(tmSvg);
    paintTreemapHot(hot);
  }
  function paintTreemapHot(node) {
    if (!tmSvg) return;
    tmSvg.classList.toggle("has-focus", !!node);
    tmRects.forEach(({ node: nd, rect }) => rect.classList.toggle("is-hot", !!node && isWithin(nd, node)));
  }

  /* ---------- "Largest in scan root" ---------- */

  const roots = tree.children;
  topList.innerHTML = roots.map((x) => `
    <li data-id="${x.id}">
      <svg aria-hidden="true"><use href="#i-folder-fill"/></svg>
      <span class="nm">${x.name}</span>
      <span class="sz">${fmt(x.size)}</span>
      <span class="bar"><span style="width:${((x.size / roots[0].size) * 100).toFixed(1)}%"></span></span>
    </li>`).join("");
  topList.querySelectorAll("li").forEach((li) => {
    const node = all[+li.dataset.id];
    li.addEventListener("pointerenter", () => setHot(node));
    li.addEventListener("pointerleave", () => setHot(null));
  });

  /* ---------- View switch ---------- */

  const viewBtns = document.querySelectorAll(".tb[data-view]");
  viewBtns.forEach((btn) => {
    btn.addEventListener("click", () => {
      if (btn.dataset.view === view) return;
      view = btn.dataset.view;
      viewBtns.forEach((b) => b.setAttribute("aria-pressed", String(b === btn)));
      hot = null;
      if (view === "sunburst") buildSunburst(); else { finishScan(); buildTreemap(); }
      setHot(null);
    });
  });
  let rz;
  addEventListener("resize", () => {
    clearTimeout(rz);
    rz = setTimeout(() => { if (view === "treemap") buildTreemap(); }, 150);
  });

  /* ---------- Scan animation (the one orchestrated moment) ---------- */

  const pathbar = $("pathbar");
  const statsEls = document.querySelectorAll(".js-stats");
  const DURATION = 2600;
  let raf = 0;
  const ease = (t) => 1 - Math.pow(1 - t, 3);

  function renderStats(t) {
    const text = `${fmt(tree.size * t)} · ${nf.format(Math.round(tree.items * t))} files`;
    statsEls.forEach((el) => (el.textContent = text));
    pathbar.classList.toggle("is-done", t >= 1);
  }

  function finishScan() {
    cancelAnimationFrame(raf);
    scanProgress = 1;
    renderStats(1);
    drawSunburst(1);
  }

  function startScan() {
    cancelAnimationFrame(raf);
    if (reduceMotion) { finishScan(); return; }
    const t0 = performance.now();
    const tick = (now) => {
      const raw = Math.min(1, (now - t0) / DURATION);
      scanProgress = ease(raw);
      if (view === "sunburst") drawSunburst(scanProgress);
      renderStats(scanProgress);
      if (raw < 1) raf = requestAnimationFrame(tick);
    };
    raf = requestAnimationFrame(tick);
  }

  $("rescan").addEventListener("click", () => {
    if (view !== "sunburst") document.querySelector('.tb[data-view="sunburst"]').click();
    setHot(null);
    scanProgress = 0;
    startScan();
  });

  buildSunburst();
  renderStats(0);
  renderInspector(tree);
  const winObs = new IntersectionObserver((entries) => {
    if (entries.some((e) => e.isIntersecting)) { winObs.disconnect(); setTimeout(startScan, 350); }
  }, { threshold: 0.25 });
  winObs.observe($("window"));

  /* ---------- Large files panel ---------- */

  const ICON = { video: "i-film", image: "i-photo", dev: "i-hammer", archive: "i-box", audio: "i-film", apps: "i-app" };
  const files = [
    ["Photos Library.photoslibrary", "~/Pictures", 16.8, "image"],
    ["Final Cut Library.fcpbundle", "~/Movies", 7.4, "video"],
    ["iOS 18 Simulator Runtime", "/Library/Developer/CoreSimulator", 6.9, "dev"],
    ["macOS-Installer.dmg", "~/Downloads", 3.8, "archive"],
    ["Screen Recording 2026-11-02.mov", "~/Movies/Screen Recordings", 2.4, "video"],
    ["Logic Pro Sound Library", "/Library/Application Support/Logic", 2.1, "audio"],
  ];
  $("files").innerHTML = files.map(([name, where, gb, cat]) => `
    <div class="file">
      <span class="ico" style="background:${CAT[cat].color}"><svg><use href="#${ICON[cat] || "i-box"}"/></svg></span>
      <span class="nm">${name}<small>${where}</small></span>
      <span class="sz">${fmt(gb)}</span>
      <span class="meter"><span style="width:${(gb / files[0][2]) * 100}%;background:${CAT[cat].color}"></span></span>
    </div>`).join("");

  /* ---------- Categories panel (derived from the same demo tree) ---------- */

  const byCat = {};
  all.filter((n) => !n.children).forEach((l) => { byCat[l.cat] = (byCat[l.cat] || 0) + l.size; });
  const cats = Object.entries(byCat).sort((a, b) => b[1] - a[1]);
  $("catStack").innerHTML = cats
    .map(([c, s]) => `<span style="flex:${s};background:${CAT[c].color}"></span>`).join("");
  $("catLegend").innerHTML = cats.slice(0, 6)
    .map(([c, s]) => `<li><i style="background:${CAT[c].color}"></i>${CAT[c].label}<b>${fmt(s)}</b></li>`).join("");

  /* ---------- Duplicates funnel ---------- */

  const funnels = [...document.querySelectorAll(".funnel")];
  funnels.forEach((f) => { f.innerHTML = "<i></i>".repeat(+f.dataset.total); });
  const lightFunnels = () => funnels.forEach((f, i) => {
    const keep = +f.dataset.keep;
    setTimeout(() => {
      [...f.children].forEach((sq, j) => sq.classList.toggle("hit", j < keep));
    }, reduceMotion ? 0 : i * 260);
  });
  const dupObs = new IntersectionObserver((entries) => {
    if (entries.some((e) => e.isIntersecting)) { dupObs.disconnect(); lightFunnels(); }
  }, { threshold: 0.4 });
  dupObs.observe($("dupes"));

  /* ---------- Latest release: version, size, date ----------
     The HTML ships a static fallback; this keeps it current after new releases. */

  (async () => {
    const els = document.querySelectorAll(".js-dl-meta");
    if (!els.length) return;
    const KEY = "marlia-release";
    let rel = null;
    try { rel = JSON.parse(sessionStorage.getItem(KEY)); } catch (e) {}
    if (!rel) {
      try {
        const res = await fetch("https://api.github.com/repos/lex1142/Marlia-Disk-Analyzer/releases/latest",
          { headers: { Accept: "application/vnd.github+json" } });
        if (!res.ok) return;
        const data = await res.json();
        const dmg = (data.assets || []).find((a) => a.name.endsWith(".dmg"));
        if (!data.tag_name || !dmg) return;
        rel = { tag: data.tag_name, size: dmg.size, date: data.published_at };
        try { sessionStorage.setItem(KEY, JSON.stringify(rel)); } catch (e) {}
      } catch (e) { return; }
    }
    // v1.0.0 → 1.0, v1.2.3 → 1.2.3
    const version = rel.tag.replace(/^v/, "").replace(/^(\d+\.\d+)\.0$/, "$1");
    const size = `${(rel.size / 1e6).toFixed(1)} MB`;
    const date = new Date(rel.date).toLocaleDateString("en-US", { month: "short", day: "numeric", year: "numeric" });
    els.forEach((el) => (el.textContent = `Version ${version} · ${size} · ${date}`));
  })();

  /* ---------- Copy build commands ---------- */

  const copyBtn = $("copyBtn");
  copyBtn.addEventListener("click", async () => {
    const cmds = $("termCode").innerText
      .split("\n").filter((l) => l.startsWith("$ ")).map((l) => l.slice(2)).join("\n");
    try {
      await navigator.clipboard.writeText(cmds);
      copyBtn.textContent = "Copied";
    } catch (e) {
      copyBtn.textContent = "Couldn’t copy";
    }
    setTimeout(() => (copyBtn.textContent = "Copy"), 1800);
  });
})();
