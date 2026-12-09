// ==UserScript==
// @name         Zen Theme Hot Reload
// @namespace    userChrome.js
// @description  Watches userChrome.css and userContent.css (as written by ZenPatcher.sh) and live-reloads them without restarting.
// @version      1.0
// @include      main
// @onlyonce
// ==/UserScript==
(function () {
  "use strict";
  console.warn("[ZenThemeReloader] SCRIPT EVALUATED");

  const WATCHED_FILES = [
    { name: "userChrome.css", sheetTypes: ["USER_SHEET", "AGENT_SHEET"] },
    { name: "userContent.css", sheetTypes: ["USER_SHEET"] },
  ];

  const sss = Cc["@mozilla.org/content/style-sheet-service;1"].getService(
    Ci.nsIStyleSheetService,
  );

class Watcher {
  constructor(fileName, sheetTypeNames) {
    this.fileName = fileName;
    this.sheetTypes = sheetTypeNames.map((t) => sss[t]);
    this.file = null;
    this.lastStamp = "";
    this.current = null; // last URI we registered
  }

  stamp(f) {
    return `${f.lastModifiedTime}:${f.fileSize}`;
  }

  init() {
    try {
      const f = Services.dirsvc.get("UChrm", Ci.nsIFile);
      f.append(this.fileName);
      this.file = f;
      if (!f.exists() || !f.isFile()) {
        console.warn(`[ZenThemeReloader] ${this.fileName} NOT FOUND at: ${f.path}`);
        return false;
      }
      this.lastStamp = this.stamp(f);
      console.warn(`[ZenThemeReloader] Watching: ${f.path}`);
      return true;
    } catch (e) {
      console.error(`[ZenThemeReloader] Init Error (${this.fileName}): ${e}`);
      return false;
    }
  }

  checkAndReload() {
    try {
      const fresh = this.file.clone();
      if (!fresh.exists()) return;
      if (fresh.fileSize === 0) return; // mid-write, retry next tick
      const s = this.stamp(fresh);
      if (s === this.lastStamp) return;
      this.lastStamp = s;
      this.reload();
    } catch (e) {
      console.error(`[ZenThemeReloader] Watch Error (${this.fileName}): ${e}`);
    }
  }

  reload() {
    try {
      const base = Services.io.newFileURI(this.file).spec;
      const next = Services.io.newURI(`${base}?r=${Date.now()}`);

      // Register the new sheet first so there is never a gap with no theme.
      for (const type of this.sheetTypes) {
        sss.loadAndRegisterSheet(next, type);
      }
      if (this.current) {
        for (const type of this.sheetTypes) {
          if (sss.sheetRegistered(this.current, type)) {
            sss.unregisterSheet(this.current, type);
          }
        }
      }
      this.current = next;
      console.warn(`[ZenThemeReloader] Reloaded: ${this.fileName}`);
    } catch (e) {
      console.error(`[ZenThemeReloader] Reload Error (${this.fileName}): ${e}`);
    }
  }
}

  const Reloader = {
    watchers: [],
    timer: null,
    init() {
      console.warn("[ZenThemeReloader] Initializing...");
      this.watchers = WATCHED_FILES.map(
        (f) => new Watcher(f.name, f.sheetTypes),
      ).filter((w) => w.init());
      if (this.watchers.length === 0) {
        console.warn("[ZenThemeReloader] No files found to watch, aborting.");
        return;
      }
      this.start();
    },
    start() {
      if (this.timer) clearInterval(this.timer);
      this.timer = setInterval(() => {
        for (const w of this.watchers) w.checkAndReload();
      }, 1000);
    },
  };

  setTimeout(() => {
    Reloader.init();
  }, 1000);
})();
