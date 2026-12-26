/* CFW External Skin Loader - Generic Public Edition
 * Themes: 图谱 (Deep Starfield) / 水墨 (Sumi Night) / 原版 (Original)
 * Features:
 *   - Dual-path support (portable <exeDir>\data & standard %USERPROFILE%\.config\clash)
 *   - Zero MutationObserver, zero backdrop-filter, paused when minimized to tray
 *   - Live Mihomo /proxies icon auto-loader with proxy-aware local cache (PNG/SVG/WebP/JPG)
 *   - Auto-inverts pure-black monochrome brand icons on dark skins
 *   - Displays live Mihomo core version on General page ("Unknown (port)" -> "Mihomo vX.Y.Z (port)")
 *   - Hot-reloads CSS edits automatically via fs.watch
 */
(function () {
  "use strict";
  const fs = require("fs");
  const path = require("path");
  const os = require("os");
  const http = require("http");
  const https = require("https");
  const crypto = require("crypto");

  const THEME_DIR = __dirname;
  const EXE_DIR = path.dirname(process.execPath);
  const PORTABLE_DATA_DIR = path.join(EXE_DIR, "data");
  const CLASH_DIR = fs.existsSync(path.join(PORTABLE_DATA_DIR, "config.yaml"))
    ? PORTABLE_DATA_DIR
    : path.join(os.homedir(), ".config", "clash");
  const ICON_DIR = path.join(THEME_DIR, "icon-cache");
  const ACTIVE_FILE = path.join(THEME_DIR, "active.txt");
  const LOG_FILE = path.join(THEME_DIR, "loader.log");

  const SKINS = {
    blueprint: { label: "图谱", cls: "cfw-skin-blueprint", file: path.join(THEME_DIR, "blueprint-dark.css") },
    washi:     { label: "水墨", cls: "cfw-skin-washi",     file: path.join(THEME_DIR, "washi-ink.css") },
    original:  { label: "原版", cls: "",                   file: "" }
  };

  // Leading decorative symbol regex (only stripped when a colorful icon is actually rendered)
  const LEAD_SYM_RE = /^[❖✦✧♪◈▷▸♫◆𝕏⌘➤◎◇⊞◉▣●⊕○•▪▫★☆►▶⚡🚀🌍🎯📲🎬🎵🤖🍎🐟]+\s*/u;
  // Pure-black monochrome brand marks inverted to crisp light ink on dark skins
  const DARK_MONO_ICON_RE = /(?:^|\/)(openai|chatgpt|x|twitter-x|apple|anthropic|claude|github|notion|vercel)\.(png|svg|webp)$/i;
  const SUPPORTED_EXTS = [".png", ".svg", ".webp", ".jpg", ".jpeg"];
  const MAX_ICON_BYTES = 2 * 1024 * 1024; // 2 MB safety cap

  const groupIconUrl = Object.create(null);   // groupName -> url
  const urlDataUri = Object.create(null);     // url -> data:image/...;base64,...
  const downloading = new Set();
  let coreVersionLabel = "";

  function log(msg) {
    try {
      const ts = new Date().toISOString();
      let lines = [];
      if (fs.existsSync(LOG_FILE)) {
        lines = fs.readFileSync(LOG_FILE, "utf8").split(/\r?\n/).filter(Boolean);
      }
      lines.push(`[${ts}] ${msg}`);
      if (lines.length > 30) lines = lines.slice(-30);
      fs.writeFileSync(LOG_FILE, lines.join("\n") + "\n", "utf8");
    } catch (_) {}
  }

  function hashKey(url) {
    return crypto.createHash("sha1").update(url).digest("hex").slice(0, 12);
  }

  function detectExtFromUrl(url) {
    try {
      const p = new URL(url).pathname.toLowerCase();
      for (const ext of SUPPORTED_EXTS) {
        if (p.endsWith(ext)) return ext === ".jpeg" ? ".jpg" : ext;
      }
    } catch (_) {}
    return ".png";
  }

  function mimeFromExt(ext) {
    switch (ext) {
      case ".svg": return "image/svg+xml";
      case ".webp": return "image/webp";
      case ".jpg":
      case ".jpeg": return "image/jpeg";
      default: return "image/png";
    }
  }

  function detectExtFromBuffer(buf, fallbackExt) {
    if (!buf || buf.length < 12) return fallbackExt;
    // PNG magic
    if (buf[0] === 0x89 && buf[1] === 0x50 && buf[2] === 0x4E && buf[3] === 0x47) return ".png";
    // JPEG magic
    if (buf[0] === 0xFF && buf[1] === 0xD8 && buf[2] === 0xFF) return ".jpg";
    // WebP magic: RIFF....WEBP
    if (buf.slice(0, 4).toString("ascii") === "RIFF" && buf.slice(8, 12).toString("ascii") === "WEBP") return ".webp";
    // SVG heuristic
    const head = buf.slice(0, 256).toString("utf8").trimStart().toLowerCase();
    if (head.startsWith("<svg") || (head.startsWith("<?xml") && head.includes("<svg"))) return ".svg";
    return fallbackExt;
  }

  function readRuntimeConfig() {
    let host = "127.0.0.1";
    let port = 9090;
    let secret = "";
    let proxyPort = 7890;
    try {
      const raw = fs.readFileSync(path.join(CLASH_DIR, "config.yaml"), "utf8");
      const mCtl = raw.match(/^external-controller:\s*["']?([^\s:"']+):(\d+)["']?/m);
      if (mCtl) {
        host = (mCtl[1] === "0.0.0.0" || mCtl[1] === "::") ? "127.0.0.1" : mCtl[1];
        port = parseInt(mCtl[2], 10) || 9090;
      }
      const mSec = raw.match(/^secret:\s*["']?([^"'\r\n]+)["']?/m);
      if (mSec) secret = mSec[1].trim();
      const mMix = raw.match(/^mixed-port:\s*(\d+)/m);
      const mHttp = raw.match(/^port:\s*(\d+)/m);
      if (mMix && parseInt(mMix[1], 10) > 0) proxyPort = parseInt(mMix[1], 10);
      else if (mHttp && parseInt(mHttp[1], 10) > 0) proxyPort = parseInt(mHttp[1], 10);
    } catch (_) {}
    return { host, port, secret, proxyPort };
  }

  function loadCachedIcon(url) {
    if (urlDataUri[url]) return urlDataUri[url];
    const base = hashKey(url);
    for (const ext of SUPPORTED_EXTS) {
      const fp = path.join(ICON_DIR, `${base}${ext}`);
      try {
        if (fs.existsSync(fp)) {
          const buf = fs.readFileSync(fp);
          if (buf.length > 40 && buf.length <= MAX_ICON_BYTES) {
            const actualExt = detectExtFromBuffer(buf, ext);
            urlDataUri[url] = `data:${mimeFromExt(actualExt)};base64,` + buf.toString("base64");
            return urlDataUri[url];
          }
        }
      } catch (_) {}
    }
    return "";
  }

  function saveDownloadedIcon(url, buf) {
    if (!buf || buf.length <= 40 || buf.length > MAX_ICON_BYTES) return;
    const ext = detectExtFromBuffer(buf, detectExtFromUrl(url));
    try { fs.mkdirSync(ICON_DIR, { recursive: true }); } catch (_) {}
    const fp = path.join(ICON_DIR, `${hashKey(url)}${ext}`);
    try { fs.writeFileSync(fp, buf); } catch (_) {}
    urlDataUri[url] = `data:${mimeFromExt(ext)};base64,` + buf.toString("base64");
    enhanceProxyGroups(true);
  }

  function fetchHttpsDirect(url, redirectsLeft, done) {
    let parsed;
    try { parsed = new URL(url); } catch (_) { return done(null); }
    if (parsed.protocol !== "https:") return done(null);

    const req = https.get(url, { timeout: 8000, headers: { "User-Agent": "CFW-Theme-Loader/1.0" } }, (res) => {
      if (res.statusCode >= 300 && res.statusCode < 400 && res.headers.location && redirectsLeft > 0) {
        res.resume();
        const nextUrl = new URL(res.headers.location, url).toString();
        return fetchHttpsDirect(nextUrl, redirectsLeft - 1, done);
      }
      if (res.statusCode !== 200) { res.resume(); return done(null); }
      const chunks = [];
      let total = 0;
      res.on("data", (c) => {
        total += c.length;
        if (total > MAX_ICON_BYTES) { req.destroy(); done(null); return; }
        chunks.push(c);
      });
      res.on("end", () => done(Buffer.concat(chunks)));
    });
    req.on("error", () => done(null));
    req.on("timeout", () => { req.destroy(); done(null); });
  }

  function fetchHttpsViaProxy(url, proxyPort, redirectsLeft, done) {
    let parsed;
    try { parsed = new URL(url); } catch (_) { return done(null); }
    if (parsed.protocol !== "https:" || !proxyPort) return done(null);

    const targetHost = parsed.hostname;
    const targetPort = parseInt(parsed.port, 10) || 443;
    const connectReq = http.request({
      host: "127.0.0.1",
      port: proxyPort,
      method: "CONNECT",
      path: `${targetHost}:${targetPort}`,
      timeout: 5000
    });

    connectReq.on("connect", (res, socket) => {
      if (res.statusCode !== 200) {
        socket.destroy();
        return done(null);
      }
      const req = https.get({
        host: targetHost,
        port: targetPort,
        path: parsed.pathname + parsed.search,
        socket: socket,
        agent: false,
        timeout: 8000,
        headers: { Host: targetHost, "User-Agent": "CFW-Theme-Loader/1.0" }
      }, (resp) => {
        if (resp.statusCode >= 300 && resp.statusCode < 400 && resp.headers.location && redirectsLeft > 0) {
          resp.resume();
          const nextUrl = new URL(resp.headers.location, url).toString();
          return fetchHttpsViaProxy(nextUrl, proxyPort, redirectsLeft - 1, done);
        }
        if (resp.statusCode !== 200) { resp.resume(); return done(null); }
        const chunks = [];
        let total = 0;
        resp.on("data", (c) => {
          total += c.length;
          if (total > MAX_ICON_BYTES) { req.destroy(); done(null); return; }
          chunks.push(c);
        });
        resp.on("end", () => done(Buffer.concat(chunks)));
      });
      req.on("error", () => done(null));
      req.on("timeout", () => { req.destroy(); done(null); });
    });

    connectReq.on("error", () => done(null));
    connectReq.on("timeout", () => { connectReq.destroy(); done(null); });
    connectReq.end();
  }

  function downloadIcon(url) {
    if (!url || !url.startsWith("https://") || downloading.has(url)) return;
    downloading.add(url);
    const cfg = readRuntimeConfig();
    fetchHttpsViaProxy(url, cfg.proxyPort, 2, (buf) => {
      if (buf && buf.length > 40) {
        downloading.delete(url);
        saveDownloadedIcon(url, buf);
      } else {
        fetchHttpsDirect(url, 2, (bufDirect) => {
          downloading.delete(url);
          if (bufDirect && bufDirect.length > 40) saveDownloadedIcon(url, bufDirect);
        });
      }
    });
  }

  function fetchGroupIcons(cb) {
    const cfg = readRuntimeConfig();
    const headers = cfg.secret ? { Authorization: `Bearer ${cfg.secret}` } : {};
    const req = http.request({
      host: cfg.host,
      port: cfg.port,
      path: "/proxies",
      method: "GET",
      headers,
      timeout: 4000
    }, (res) => {
      if (res.statusCode !== 200) { res.resume(); if (cb) cb(0, 0); return; }
      const chunks = [];
      res.on("data", (c) => chunks.push(c));
      res.on("end", () => {
        let total = 0;
        let cached = 0;
        try {
          const data = JSON.parse(Buffer.concat(chunks).toString("utf8"));
          const proxies = (data && data.proxies) || {};
          Object.keys(proxies).forEach((name) => {
            const ic = proxies[name] && proxies[name].icon;
            if (typeof ic === "string" && ic.startsWith("https://")) {
              if (!groupIconUrl[name]) {
                groupIconUrl[name] = ic;
              }
              const target = groupIconUrl[name];
              total++;
              if (loadCachedIcon(target)) cached++;
              else downloadIcon(target);
            }
          });
        } catch (_) {}
        if (cb) cb(total, cached);
      });
    });
    req.on("error", () => { if (cb) cb(0, 0); });
    req.on("timeout", () => { req.destroy(); if (cb) cb(0, 0); });
    req.end();
  }

  function fetchCoreVersion(cb) {
    const cfg = readRuntimeConfig();
    const headers = cfg.secret ? { Authorization: `Bearer ${cfg.secret}` } : {};
    const req = http.request({
      host: cfg.host,
      port: cfg.port,
      path: "/version",
      method: "GET",
      headers,
      timeout: 4000
    }, (res) => {
      if (res.statusCode !== 200) { res.resume(); if (cb) cb(""); return; }
      const chunks = [];
      res.on("data", (c) => chunks.push(c));
      res.on("end", () => {
        let label = "";
        try {
          const data = JSON.parse(Buffer.concat(chunks).toString("utf8"));
          if (data && data.version) {
            label = `${data.meta ? "Mihomo " : ""}${data.version}`;
            coreVersionLabel = label;
          }
        } catch (_) {}
        if (cb) cb(label);
      });
    });
    req.on("error", () => { if (cb) cb(""); });
    req.on("timeout", () => { req.destroy(); if (cb) cb(""); });
    req.end();
  }

  function getFirstTextNode(el) {
    for (let i = 0; i < el.childNodes.length; i++) {
      const n = el.childNodes[i];
      if (n.nodeType === 3 && n.nodeValue && n.nodeValue.trim().length > 0) return n;
    }
    return null;
  }

  function enhanceGeneralCoreVersion() {
    if (!coreVersionLabel) return;
    const els = document.querySelectorAll(".main-general-view .item-right .clickable");
    if (!els.length) return;
    els.forEach((el) => {
      const tn = getFirstTextNode(el);
      if (!tn) return;
      const m = tn.nodeValue.trim().match(/^Unknown\s*\((\d+)\)$/);
      if (m) {
        tn.nodeValue = `${coreVersionLabel} (${m[1]})`;
      }
    });
  }

  function readActiveSkin() {
    try {
      const raw = fs.readFileSync(ACTIVE_FILE, "utf8").trim().toLowerCase();
      if (Object.prototype.hasOwnProperty.call(SKINS, raw)) return raw;
    } catch (_) {}
    return "blueprint";
  }

  function saveActiveSkin(name) {
    try { fs.writeFileSync(ACTIVE_FILE, name + "\n", "utf8"); } catch (_) {}
  }

  let currentSkin = readActiveSkin();

  function enhanceProxyGroups(force) {
    const sel = force
      ? ".proxy-section-name-left"
      : `.proxy-section-name-left:not([data-cfw-icon-state="${currentSkin}"])`;
    const els = document.querySelectorAll(sel);
    if (!els.length) return;

    const wantIcon = currentSkin !== "original";
    els.forEach((el) => {
      const tn = getFirstTextNode(el);
      if (!tn) return;

      let orig = el.dataset.origName;
      if (!orig) {
        orig = tn.nodeValue.trim();
        el.dataset.origName = orig;
      }

      const oldImg = el.querySelector("img.cfw-group-icon");
      const url = groupIconUrl[orig] || "";
      const dataUri = url ? (urlDataUri[url] || loadCachedIcon(url)) : "";

      if (wantIcon && dataUri) {
        const clean = orig.replace(LEAD_SYM_RE, "").trim() || orig;
        if (tn.nodeValue !== clean) tn.nodeValue = clean;
        let img = oldImg;
        if (!img) {
          img = document.createElement("img");
          img.className = "cfw-group-icon";
          img.alt = "";
          img.src = dataUri;
          el.insertBefore(img, el.firstChild);
        } else if (img.src !== dataUri) {
          img.src = dataUri;
        }
        img.classList.toggle("cfw-icon-mono", DARK_MONO_ICON_RE.test(url));
        el.setAttribute("data-cfw-icon-state", currentSkin);
      } else {
        if (oldImg) oldImg.remove();
        if (tn.nodeValue !== orig) tn.nodeValue = orig;
        el.setAttribute("data-cfw-icon-state", currentSkin);
      }
    });
  }

  function applySkin(name, persist) {
    if (!Object.prototype.hasOwnProperty.call(SKINS, name)) name = "blueprint";
    currentSkin = name;
    if (persist) saveActiveSkin(name);

    const html = document.documentElement;
    Object.values(SKINS).forEach((s) => {
      if (s.cls) html.classList.remove(s.cls);
    });

    let styleEl = document.getElementById("cfw-custom-skin-style");
    const skin = SKINS[name];
    if (name === "original" || !skin.file) {
      if (styleEl) styleEl.remove();
    } else {
      try {
        const css = fs.readFileSync(skin.file, "utf8");
        if (!styleEl) {
          styleEl = document.createElement("style");
          styleEl.id = "cfw-custom-skin-style";
          (document.head || html).appendChild(styleEl);
        }
        styleEl.textContent = css;
        html.classList.add(skin.cls);
      } catch (err) {
        log(`ERR read css ${skin.file}: ${err.message}`);
      }
    }

    const sw = document.getElementById("cfw-skin-switcher");
    if (sw) {
      sw.querySelectorAll("button[data-skin]").forEach((btn) => {
        btn.classList.toggle("active", btn.getAttribute("data-skin") === name);
      });
    }

    enhanceProxyGroups(true);
  }

  function mountSwitcher() {
    if (!document.body || document.getElementById("cfw-skin-switcher")) return;

    if (!document.getElementById("cfw-skin-switcher-base")) {
      const base = document.createElement("style");
      base.id = "cfw-skin-switcher-base";
      base.textContent = `
        #cfw-skin-switcher {
          position: fixed;
          left: 8px;
          bottom: 8px;
          width: 154px;
          height: 28px;
          z-index: 9999;
          display: flex;
          align-items: center;
          gap: 2px;
          padding: 3px;
          border-radius: 999px;
          border: 1px solid rgba(128, 128, 128, 0.35);
          background: #1A1D24;
          box-sizing: border-box;
          user-select: none;
          -webkit-app-region: no-drag;
        }
        #cfw-skin-switcher button {
          flex: 1;
          height: 20px;
          border: 0;
          border-radius: 999px;
          background: transparent;
          color: #cbd5e1;
          font-size: 11px;
          font-weight: 500;
          line-height: 20px;
          padding: 0;
          cursor: pointer;
          font-family: "Microsoft YaHei UI", "Segoe UI", sans-serif !important;
        }
        #cfw-skin-switcher button.active {
          background: #3aa1cc;
          color: #ffffff;
          font-weight: 600;
        }
        img.cfw-group-icon {
          width: 19px;
          height: 19px;
          border-radius: 5px;
          margin-right: 8px;
          flex-shrink: 0;
          object-fit: contain;
          vertical-align: middle;
        }
      `;
      (document.head || document.documentElement).appendChild(base);
    }

    const wrap = document.createElement("div");
    wrap.id = "cfw-skin-switcher";
    wrap.title = "一键切换 CFW 皮肤（图谱 / 水墨 / 原版）";
    ["blueprint", "washi", "original"].forEach((key) => {
      const btn = document.createElement("button");
      btn.type = "button";
      btn.setAttribute("data-skin", key);
      btn.textContent = SKINS[key].label;
      if (key === currentSkin) btn.classList.add("active");
      btn.addEventListener("click", (e) => {
        e.stopPropagation();
        applySkin(key, true);
        log(`SWITCH skin=${key}`);
      });
      wrap.appendChild(btn);
    });
    document.body.appendChild(wrap);
  }

  // Optional user-supplied icon-map.json override (not required if config uses icon:)
  function loadOptionalIconMap() {
    try {
      const fp = path.join(THEME_DIR, "icon-map.json");
      if (!fs.existsSync(fp)) return 0;
      const obj = JSON.parse(fs.readFileSync(fp, "utf8"));
      let n = 0;
      Object.keys(obj || {}).forEach((name) => {
        const ic = obj[name];
        if (typeof ic === "string" && ic.startsWith("https://")) {
          groupIconUrl[name] = ic;
          if (loadCachedIcon(ic)) n++;
          else downloadIcon(ic);
        }
      });
      return n;
    } catch (_) { return 0; }
  }

  function init() {
    const seeded = loadOptionalIconMap();
    applySkin(currentSkin, false);
    mountSwitcher();
    setTimeout(mountSwitcher, 800);
    log(`LOADED skin=${currentSkin} seed_icons=${seeded}`);

    let tries = 0;
    function pollController() {
      fetchGroupIcons((total, cached) => {
        if (total > 0) {
          log(`ICONS live loaded=${total} cached=${cached}`);
          enhanceProxyGroups(true);
        } else if (++tries < 5) {
          setTimeout(pollController, 3000);
        }
      });
    }
    pollController();

    let verTries = 0;
    function pollVersion() {
      fetchCoreVersion((lbl) => {
        if (lbl) {
          log(`CORE version=${lbl}`);
          enhanceGeneralCoreVersion();
        } else if (++verTries < 5) {
          setTimeout(pollVersion, 3000);
        }
      });
    }
    pollVersion();

    // Lightweight sidebar navigation hook (zero overhead on proxy clicks)
    document.addEventListener("click", (e) => {
      if (e.target && e.target.closest && e.target.closest(".left-side")) {
        setTimeout(() => { enhanceProxyGroups(false); enhanceGeneralCoreVersion(); }, 60);
        setTimeout(() => { enhanceProxyGroups(false); enhanceGeneralCoreVersion(); }, 240);
      }
    }, true);

    // Cheap 4s short-circuit guard (skipped entirely while minimized to tray)
    setInterval(() => {
      if (document.hidden) return;
      if (Object.keys(groupIconUrl).length > 0) {
        enhanceProxyGroups(false);
      }
      if (coreVersionLabel) {
        enhanceGeneralCoreVersion();
      }
    }, 4000);

    // Hot-reload CSS edits on save
    try {
      let timer = null;
      fs.watch(THEME_DIR, (_evt, filename) => {
        if (!filename) return;
        if (filename.endsWith(".css") || filename === "active.txt") {
          if (timer) clearTimeout(timer);
          timer = setTimeout(() => {
            applySkin(readActiveSkin(), false);
          }, 150);
        }
      });
    } catch (_) {}
  }

  if (document.readyState === "loading") {
    document.addEventListener("DOMContentLoaded", init, { once: true });
  } else {
    init();
  }
})();
