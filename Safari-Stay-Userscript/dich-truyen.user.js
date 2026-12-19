// ==UserScript==
// @name         Dịch Truyện Tranh Trực Tiếp (Safari iOS)
// @namespace    https://comictrans.local/
// @version      5.1.0
// @description  Chống tuyệt đối trò Đảo Tab (Tab-Under mở web QC ở Tab 1 đẩy truyện sang Tab 2), dịch cuốn chiếu siêu nhanh & chỉnh Font trực tiếp.
// @author       ComicTrans
// @match        *://*/*
// @grant        GM_xmlhttpRequest
// @grant        GM_setValue
// @grant        GM_getValue
// @grant        unsafeWindow
// @connect      *
// @run-at       document-start
// ==/UserScript==

(function () {
  "use strict";
  if (window.__CT_USERSCRIPT_V51__ || window.top !== window.self) return;
  window.__CT_USERSCRIPT_V51__ = true;

  function loadPref(key, fallback) {
    try {
      if (typeof GM_getValue === "function") {
        const v = GM_getValue(key);
        if (v !== undefined && v !== null) return v;
      }
    } catch (e) {}
    try {
      const raw = localStorage.getItem("__ct4_" + key);
      return raw !== null ? JSON.parse(raw) : fallback;
    } catch (e) {
      return fallback;
    }
  }

  function savePref(key, val) {
    try {
      if (typeof GM_setValue === "function") GM_setValue(key, val);
    } catch (e) {}
    try {
      localStorage.setItem("__ct4_" + key, JSON.stringify(val));
    } catch (e) {}
  }

  const LANG_MAP = {
    auto: { label: "Tự động (Anh/Trung/Hàn/Nhật)", ocr: "auto", gtx: "auto", vertical: false },
    chs: { label: "Trung (Giản thể)", ocr: "chs", gtx: "zh-CN", vertical: false },
    cht: { label: "Trung (Phồn thể)", ocr: "cht", gtx: "zh-TW", vertical: false },
    kor: { label: "Hàn (Manhwa)", ocr: "kor", gtx: "ko", vertical: false },
    jpn_v: { label: "Nhật (Manga chữ dọc)", ocr: "jpn", gtx: "ja", vertical: true },
    jpn: { label: "Nhật (Chữ ngang)", ocr: "jpn", gtx: "ja", vertical: false },
    eng: { label: "Anh (Comic)", ocr: "eng", gtx: "en", vertical: false }
  };

  const FONT_MAP = {
    comic_hand: {
      label: "Viết tay Truyện tranh",
      css: '"Patrick Hand", "Arial Rounded MT Bold", -apple-system, sans-serif'
    },
    comic_round: {
      label: "Tròn mềm Webtoon",
      css: '"Mali", "Arial Rounded MT Bold", -apple-system, sans-serif'
    },
    modern_vn: {
      label: "Hiện đại rõ nét",
      css: '"Be Vietnam Pro", -apple-system, BlinkMacSystemFont, sans-serif'
    },
    condensed: {
      label: "Chữ hẹp (Nhét câu dài)",
      css: '"Avenir Next Condensed", "Arial Narrow", -apple-system, sans-serif'
    },
    ios_sf: {
      label: "Mặc định iPhone (SF)",
      css: '-apple-system, BlinkMacSystemFont, "SF Pro Text", sans-serif'
    },
    serif_ancient: {
      label: "Cổ trang / Tiên hiệp",
      css: 'Georgia, "Times New Roman", serif'
    }
  };

  const hostKey = "zapped_" + (location.hostname || "default");

  const state = {
    langKey: loadPref("langKey", "auto"),
    autoScroll: Boolean(loadPref("autoScroll", true)),
    adBlock: Boolean(loadPref("adBlock", true)),
    zappedTokens: Array.isArray(loadPref(hostKey, [])) ? loadPref(hostKey, []) : [],
    zapMode: false,
    blockedCount: 0,
    fontKey: loadPref("fontKey", "comic_hand"),
    fontScale: Number(loadPref("fontScale", 0.95)) || 0.95,
    maxFontPx: Number(loadPref("maxFontPx", 15)) || 15,
    boldText: Boolean(loadPref("boldText", true)),
    ocrKey: String(loadPref("ocrKey", "") || "").trim(),
    geminiKey: String(loadPref("geminiKey", "") || "").trim(),
    groqKey: String(loadPref("groqKey", "") || "").trim(),
    overlaysVisible: true,
    panelOpen: false,
    advOpen: false,
    queue: [],
    inflight: 0,
    tracked: new Map(),
    textCache: new Map(),
    rootLayer: null,
    syncScheduled: false,
    onBlockedCallback: null
  };

  function hasPersonalKey() {
    return Boolean(state.geminiKey || state.groqKey || state.ocrKey);
  }

  function getMaxInflight() {
    // Key dùng chung helloworld chỉ cho chạy tuần tự 1 luồng tránh bị chặn 429; có key riêng mở 3 luồng siêu tốc!
    return hasPersonalKey() ? 3 : 1;
  }

  function syncAdBlockFlagToDOM() {
    if (document.documentElement) {
      document.documentElement.setAttribute("data-ct-adblock", state.adBlock ? "1" : "0");
      document.documentElement.classList.toggle("__ct_adblock_active__", state.adBlock);
    }
  }
  syncAdBlockFlagToDOM();

  // =========================================================================
  // TẦNG 1: KHIÊN MAIN-WORLD CHỐNG ĐẢO TAB (ANTI-TAB-UNDER) & KHÓA POPUP
  // Diệt tận gốc chiêu: Đẩy Trang Truyện (A) sang Tab 2 rồi đổi Tab 1 thành Trang QC (B)!
  // =========================================================================

  function installMainWorldAntiTabUnder(win) {
    if (!win || win.__CT_MAIN_SHIELD_V51__) return;
    win.__CT_MAIN_SHIELD_V51__ = true;

    const doc = win.document;
    try {
      if (doc && doc.documentElement) {
        doc.documentElement.setAttribute("data-ct-main-ok", "1");
      }
    } catch (e) {}

    function isShieldOn() {
      const root = doc && doc.documentElement;
      return !root || root.getAttribute("data-ct-adblock") !== "0";
    }

    function notifyBlocked() {
      try { win.dispatchEvent(new win.CustomEvent("__ct_shield_blocked__")); } catch (e) {}
    }

    const AD_KEYWORDS = [
      "doubleclick.", "googlesyndication.", "googleadservices.", "popads.", "popcash.",
      "exoclick.", "juicyads.", "trafficjunky.", "propellerads.", "adsterra.",
      "hilltopads.", "tsyndicate.", "onclickalgo.", "onclickmax.", "onclickperformance.",
      "magsrv.", "realsrv.", "clksite.", "acscdn.", "a-ads.", "adnxs.", "taboola.",
      "outbrain.", "mgid.", "popunder", "tabunder", "aclib", "bet88", "8xbet", "okvip",
      "f8bet", "jun88", "new88", "hi88", "mb66", "789bet", "kubet", "shbet", "go88",
      "sunwin", "rikvip", "fb88", "w88", "188bet", "fun88", "bk8", "ae888", "s666",
      "ee88", "qh88", "mu88", "tk88", "vn88", "1xbet", "shopee.", "shope.ee", "lazada.",
      "vt.tiktok.com", "itunes.apple.com", "apps.apple.com", "bit.ly/", "tinyurl.com/"
    ];

    const BAD_SCHEMES = [
      "shopee:", "shopeevn:", "lazada:", "tiktok:", "itms-apps:", "itms-appss:",
      "itms:", "intent:", "tbopen:", "alipays:"
    ];

    function getRoot(host) {
      const p = String(host || "").toLowerCase().split(".").filter(Boolean);
      if (p.length <= 2) return p.join(".");
      const l2 = p.slice(-2).join(".");
      if (/^(com|net|org|co|gov|edu)\.[a-z]{2}$/.test(l2) && p.length >= 3) return p.slice(-3).join(".");
      return l2;
    }

    function isSameSite(h1, h2) {
      if (!h1 || !h2) return true;
      return getRoot(h1) === getRoot(h2);
    }

    function isSearchEngine() {
      const h = win.location.hostname.toLowerCase();
      return h.includes("google.") || h.includes("bing.com") || h.includes("duckduckgo.com");
    }

    function isCaptchaOrSafeEmbed(str) {
      const s = String(str || "").toLowerCase();
      return (
        s.includes("challenges.cloudflare.com") ||
        s.includes("turnstile") ||
        s.includes("recaptcha") ||
        s.includes("hcaptcha") ||
        s.includes("disqus.com")
      );
    }

    function isAdOrHijackURL(raw) {
      if (!raw) return false;
      const s = String(raw).trim().toLowerCase();
      if (!s || s === "#" || s.startsWith("javascript:")) return false;
      if (isCaptchaOrSafeEmbed(s)) return false;
      for (let i = 0; i < BAD_SCHEMES.length; i++) {
        if (s.startsWith(BAD_SCHEMES[i])) return true;
      }
      try {
        const u = new win.URL(raw, win.location.href);
        const proto = u.protocol.toLowerCase();
        if (proto !== "http:" && proto !== "https:" && proto !== "blob:" && proto !== "data:") return true;
        if (isSameSite(u.hostname, win.location.hostname)) {
          const pathQ = (u.pathname + u.search).toLowerCase();
          if (/\/(ads?|banner|popunder|tabunder|out|redirect|aff)(\/|\?|$)/.test(pathQ)) return true;
          return false;
        }
        const full = u.href.toLowerCase();
        for (let i = 0; i < AD_KEYWORDS.length; i++) {
          if (full.includes(AD_KEYWORDS[i])) return true;
        }
      } catch (e) {}
      return false;
    }

    let lastUserTouchTime = 0;
    const realSetTimeout = win.setTimeout.bind(win);

    // 1. KHÓA CỨNG THUỘC TÍNH target="_blank" TRÊN TOÀN BỘ THẺ <a> VÀ <base>
    // Không cho bất kỳ script quảng cáo nào gán a.target = "_blank" để đẩy Trang A sang Tab 2!
    try {
      const targetDesc = Object.getOwnPropertyDescriptor(win.HTMLAnchorElement.prototype, "target");
      Object.defineProperty(win.HTMLAnchorElement.prototype, "target", {
        configurable: true,
        get: function () {
          if (isShieldOn()) return "";
          return targetDesc && targetDesc.get ? targetDesc.get.call(this) : "";
        },
        set: function (val) {
          if (isShieldOn() && String(val).toLowerCase() !== "_self" && String(val) !== "") {
            this.removeAttribute("target");
            return;
          }
          if (targetDesc && targetDesc.set) targetDesc.set.call(this, val);
        }
      });
    } catch (e) {}

    try {
      const origSetAttr = win.Element.prototype.setAttribute;
      win.Element.prototype.setAttribute = function (name, val) {
        const lowerName = String(name || "").toLowerCase();
        const tag = String(this.tagName || "").toUpperCase();
        if (isShieldOn()) {
          if ((tag === "A" || tag === "BASE" || tag === "FORM") && lowerName === "target") {
            const lv = String(val || "").toLowerCase();
            if (lv && lv !== "_self") {
              notifyBlocked();
              return;
            }
          }
          if (tag === "SCRIPT" && lowerName === "src" && isAdOrHijackURL(val)) {
            notifyBlocked();
            return;
          }
        }
        return origSetAttr.apply(this, arguments);
      };
    } catch (e) {}

    // 2. CHẶN setTimeout CHUYỂN HƯỚNG TAB 1 SANG WEB QUẢNG CÁO (TRANG B) NGAY SAU KHI CHẠM TAY!
    // Mánh Tab-Under luôn gọi setTimeout(() => { location.href = "https://trang-B-qc..." }, 10..500)
    try {
      win.setTimeout = function (fn, delay) {
        if (isShieldOn() && typeof fn === "function") {
          try {
            const code = Function.prototype.toString.call(fn).toLowerCase();
            const nearTouch = Date.now() - lastUserTouchTime < 1800;
            const redirectsLocation =
              code.includes("location.href") ||
              code.includes("location.replace") ||
              code.includes("location.assign") ||
              code.includes("document.location") ||
              code.includes("window.location");
            const looksLikeTabUnder =
              code.includes("popunder") ||
              code.includes("tabunder") ||
              code.includes("_blank") ||
              (nearTouch && redirectsLocation && (Number(delay) || 0) < 2500);
            if (looksLikeTabUnder) {
              notifyBlocked();
              return 0;
            }
          } catch (e) {}
        }
        return realSetTimeout.apply(win, arguments);
      };
    } catch (e) {}

    // 3. CHẶN ĐĂNG KÝ SỰ KIỆN POP-UNDER / TAB-UNDER TRÊN window & document
    function isSuspiciousPopListener(fn, targetObj) {
      if (typeof fn !== "function") return false;
      try {
        const code = Function.prototype.toString.call(fn).toLowerCase();
        if (
          code.includes("popunder") || code.includes("tabunder") || code.includes("popads") ||
          code.includes("adsterra") || code.includes("aclib") || code.includes("exoclick") ||
          code.includes("tsyndicate") || code.includes("onclickalgo") || code.includes("pushown")
        ) {
          return true;
        }
        const isGlobal = targetObj === win || targetObj === doc || (doc && targetObj === doc.body) || (doc && targetObj === doc.documentElement);
        if (isGlobal) {
          if (code.includes("_blank") && (code.includes("location") || code.includes("createelement") || code.includes("open("))) {
            return true;
          }
          if (code.includes("window.open") || code.includes(".open(")) {
            return true;
          }
        }
      } catch (e) {}
      return false;
    }

    try {
      const origAddEL = win.EventTarget.prototype.addEventListener;
      win.EventTarget.prototype.addEventListener = function (type, listener, options) {
        if (isShieldOn()) {
          if (
            type === "click" || type === "auxclick" || type === "mousedown" || type === "mouseup" ||
            type === "touchstart" || type === "touchend" || type === "pointerdown" || type === "pointerup"
          ) {
            if (isSuspiciousPopListener(listener, this)) {
              notifyBlocked();
              return;
            }
          }
        }
        return origAddEL.apply(this, arguments);
      };
    } catch (e) {}

    // Khóa luôn document.onclick / window.onclick kiểu gán trực tiếp
    ["onclick", "onmousedown", "onmouseup", "ontouchstart", "ontouchend"].forEach(function (prop) {
      [win, doc].forEach(function (obj) {
        if (!obj) return;
        try {
          Object.defineProperty(obj, prop, {
            configurable: true,
            get: function () { return null; },
            set: function (fn) {
              if (isShieldOn() && isSuspiciousPopListener(fn, obj)) {
                notifyBlocked();
                return;
              }
            }
          });
        } catch (e) {}
      });
    });

    // 4. KHÓA CỨNG window.open & iframe.contentWindow.open
    function makeFakeWin() {
      const dummy = {
        closed: false, opener: null,
        focus: function () {}, blur: function () {}, close: function () {}, postMessage: function () {},
        document: { write: function () {}, open: function () {}, close: function () {} },
        location: { href: "about:blank", assign: function () {}, replace: function () {} }
      };
      try {
        return new Proxy(dummy, {
          get: function (t, p) { return p in t ? t[p] : function () {}; },
          set: function () { return true; }
        });
      } catch (e) { return dummy; }
    }

    function lockWindowOpenOn(winObj) {
      if (!winObj) return;
      try {
        const realOpen = winObj.open;
        const guardedOpen = function () {
          if (!isShieldOn()) return realOpen ? realOpen.apply(winObj, arguments) : null;
          notifyBlocked();
          return makeFakeWin();
        };
        Object.defineProperty(winObj, "open", { configurable: false, writable: false, value: guardedOpen });
      } catch (e) {
        try { winObj.open = function () { notifyBlocked(); return makeFakeWin(); }; } catch (e2) {}
      }
    }
    lockWindowOpenOn(win);

    try {
      const origCreateEl = win.Document.prototype.createElement;
      win.Document.prototype.createElement = function (tagName) {
        const el = origCreateEl.apply(this, arguments);
        const tag = String(tagName || "").toLowerCase();
        if (isShieldOn() && tag === "iframe") {
          el.addEventListener("load", function () {
            try { if (el.contentWindow) lockWindowOpenOn(el.contentWindow); } catch (e) {}
          });
          realSetTimeout(function () {
            try { if (el.contentWindow) lockWindowOpenOn(el.contentWindow); } catch (e) {}
          }, 0);
        }
        return el;
      };
    } catch (e) {}

    // 5. KHÓA a.click() TỰ ĐỘNG BẰNG JS (Đặc biệt là trò tự tạo <a href="Trang_A" target="_blank">.click() để đảo tab!)
    try {
      const origAClick = win.HTMLAnchorElement.prototype.click;
      win.HTMLAnchorElement.prototype.click = function () {
        if (isShieldOn()) {
          const href = this.getAttribute("href") || this.href || "";
          const hadBlank = (this.getAttribute("target") || "").toLowerCase() === "_blank";
          this.removeAttribute("target");
          if (isAdOrHijackURL(href)) {
            notifyBlocked();
            return;
          }
          try {
            const u = new win.URL(href, win.location.href);
            // Nếu script tự gọi a.click() tới domain khác HOẶC tự gọi a.click() với target=_blank (mánh Đảo Tab!) -> CHẶN NGAY!
            if (!isSameSite(u.hostname, win.location.hostname) || hadBlank || !this.isConnected) {
              notifyBlocked();
              return;
            }
          } catch (e) {}
        }
        return origAClick.apply(this, arguments);
      };
    } catch (e) {}

    // 6. KIỂM SOÁT TOÀN BỘ CHẠM & CLICK: CƯỚP QUYỀN ĐIỀU HƯỚNG HỢP LỆ & CẮT ĐỨT BỌN SCRIPT ĐẢO TAB PHÍA SAU!
    function isInvisibleOverlay(el) {
      if (!el || !el.getBoundingClientRect) return false;
      if (el.closest && el.closest("#__ct_us_fab__, #__ct_us_root__, #__ct_zap_banner__")) return false;
      if (isCaptchaOrSafeEmbed((el.id || "") + " " + (el.className || ""))) return false;
      const r = el.getBoundingClientRect();
      if (r.width < win.innerWidth * 0.55 || r.height < win.innerHeight * 0.35) return false;
      const st = win.getComputedStyle(el);
      if (st.position !== "fixed" && st.position !== "absolute") return false;
      const op = parseFloat(st.opacity);
      const bg = st.backgroundColor || "";
      const transparent = op < 0.12 || bg === "transparent" || bg === "rgba(0, 0, 0, 0)";
      if (transparent && !(el.querySelector && el.querySelector("img"))) return true;
      return false;
    }

    function interceptInteraction(ev) {
      if (!isShieldOn()) return;
      lastUserTouchTime = Date.now();

      // Luôn xóa thẻ <base target="_blank"> nếu web lén chèn vào
      if (doc) {
        const baseNodes = doc.querySelectorAll("base[target]");
        for (let i = 0; i < baseNodes.length; i++) baseNodes[i].removeAttribute("target");
      }

      const t = ev.target;
      if (!t || (t.closest && t.closest("#__ct_us_fab__, #__ct_us_root__, #__ct_zap_banner__"))) return;

      if (isInvisibleOverlay(t)) {
        ev.preventDefault();
        ev.stopImmediatePropagation();
        try { t.remove(); } catch (e) {}
        notifyBlocked();
        return;
      }

      const a = t.closest ? t.closest("a") : null;

      // Trường hợp A: Người dùng chạm vào ảnh truyện hoặc vùng trống (KHÔNG phải link, KHÔNG phải nút bấm menu)
      // -> Cắt sự kiện click/mouseup không cho nổi bọt lên document để bọn script Tab-Under không bắt được cú chạm!
      if (!a) {
        if (ev.type === "click" || ev.type === "auxclick") {
          const isInteractiveUI =
            t.closest &&
            t.closest('button, input, select, textarea, label, summary, [role="button"], nav, header');
          if (!isInteractiveUI && (t.tagName === "IMG" || t === doc.body || t === doc.documentElement)) {
            ev.stopImmediatePropagation();
          }
        }
        return;
      }

      // Trường hợp B: Người dùng chạm vào thẻ <a>
      if (isInvisibleOverlay(a)) {
        ev.preventDefault();
        ev.stopImmediatePropagation();
        try { a.remove(); } catch (e) {}
        notifyBlocked();
        return;
      }

      const hadBlankAttr = (a.getAttribute("target") || "").toLowerCase() === "_blank";
      a.removeAttribute("target");

      const rawHref = a.getAttribute("href") || a.href || "";
      if (!rawHref || rawHref === "#" || rawHref.toLowerCase().startsWith("javascript:")) {
        return;
      }

      // Nếu là link quảng cáo / gọi app ngoài -> khóa cứng từ touchstart!
      if (isAdOrHijackURL(rawHref)) {
        if (ev.type === "touchstart" || ev.type === "pointerdown" || ev.type === "mousedown") {
          a.setAttribute("data-ct-blocked-href", rawHref);
          a.removeAttribute("href");
        }
        ev.preventDefault();
        ev.stopImmediatePropagation();
        notifyBlocked();
        return;
      }

      try {
        const u = new win.URL(rawHref, win.location.href);
        const same = isSameSite(u.hostname, win.location.hostname);
        const cleanTarget = u.href.split("#")[0];
        const cleanCurrent = win.location.href.split("#")[0];

        // PHÁT HIỆN MÁNH TAB-UNDER KINH ĐIỂN:
        // Thẻ <a> tự trỏ về ĐÚNG URL TRANG ĐANG ĐỌC kèm target="_blank" (để đẩy trang hiện tại sang Tab 2 rồi đổi Tab 1 sang QC)!
        if (same && cleanTarget === cleanCurrent && (hadBlankAttr || a.querySelector("img"))) {
          ev.preventDefault();
          ev.stopImmediatePropagation();
          notifyBlocked();
          return;
        }

        if (!same && !isSearchEngine()) {
          const wrapsMedia = Boolean(a.querySelector && a.querySelector("img, video, iframe, canvas"));
          if (hadBlankAttr || wrapsMedia) {
            if (ev.type === "touchstart" || ev.type === "pointerdown" || ev.type === "mousedown") {
              a.setAttribute("data-ct-blocked-href", rawHref);
              a.removeAttribute("href");
            }
            ev.preventDefault();
            ev.stopImmediatePropagation();
            notifyBlocked();
            return;
          }
        }

        // KHI BẤM LINK HỢP LỆ CÙNG TRANG TRUYỆN (VD: Chương sau, Chương trước, Chọn truyện):
        // Cướp sự kiện click ngay ở tầng Capture, NGĂN KHÔNG CHO SCRIPT ĐẢO TAB CỦA WEB NHẬN ĐƯỢC CLICK,
        // và tự chuyển hướng mượt ngay trên Tab 1!
        if (same && ev.type === "click" && cleanTarget !== cleanCurrent) {
          ev.preventDefault();
          ev.stopImmediatePropagation();
          win.location.assign(u.href);
          return;
        }
      } catch (e) {}
    }

    ["touchstart", "pointerdown", "mousedown", "touchend", "mouseup", "click", "auxclick"].forEach(function (evtName) {
      win.addEventListener(evtName, interceptInteraction, { capture: true, passive: false });
      // Đăng ký thêm ở cuối Bubble Phase để chặn hậu kiểm nếu có gì lọt
      win.addEventListener(evtName, function (ev) {
        if (!isShieldOn()) return;
        const a = ev.target && ev.target.closest ? ev.target.closest("a") : null;
        if (a) a.removeAttribute("target");
      }, { capture: false, passive: true });
    });
  }

  function injectShieldIntoMainWorld() {
    // Đường 1: Gọi trực tiếp qua unsafeWindow của Stay (vượt mọi CSP của trang web!)
    try {
      if (typeof unsafeWindow !== "undefined") {
        installMainWorldAntiTabUnder(unsafeWindow);
      }
    } catch (e) {}

    // Đường 2: Tiêm thẻ <script> trực tiếp vào DOM thật của trang
    try {
      if (!document.documentElement || document.documentElement.getAttribute("data-ct-main-ok") !== "1") {
        const s = document.createElement("script");
        s.textContent = "(" + installMainWorldAntiTabUnder.toString() + ")(window);";
        (document.head || document.documentElement).appendChild(s);
        s.remove();
      }
    } catch (e) {}

    // Đường 3: Dự phòng qua blob: URL nếu inline script bị chặn
    try {
      if (document.documentElement && document.documentElement.getAttribute("data-ct-main-ok") !== "1") {
        const blob = new Blob(["(" + installMainWorldAntiTabUnder.toString() + ")(window);"], {
          type: "text/javascript"
        });
        const u = URL.createObjectURL(blob);
        const s2 = document.createElement("script");
        s2.src = u;
        (document.head || document.documentElement).appendChild(s2);
        setTimeout(() => {
          s2.remove();
          URL.revokeObjectURL(u);
        }, 1200);
      }
    } catch (e) {}

    // Đường 4: Chạy luôn cả ở Content-Script World để bọc lót 2 tầng DOM
    try {
      installMainWorldAntiTabUnder(window);
    } catch (e) {}
  }

  if (document.documentElement) {
    injectShieldIntoMainWorld();
  } else {
    const bootObs = new MutationObserver(() => {
      if (document.documentElement) {
        bootObs.disconnect();
        syncAdBlockFlagToDOM();
        injectShieldIntoMainWorld();
      }
    });
    bootObs.observe(document, { childList: true });
  }

  window.addEventListener("__ct_shield_blocked__", () => {
    state.blockedCount++;
    if (typeof state.onBlockedCallback === "function") state.onBlockedCallback();
  });

  // =========================================================================
  // TẦNG 2: QUÉT ẨN BANNER GIF / VIDEO / POPUP QUẢNG CÁO
  // =========================================================================

  const AD_HOST_SNIPPETS = [
    "doubleclick.", "googlesyndication.", "googleadservices.", "popads.", "popcash.",
    "exoclick.", "juicyads.", "trafficjunky.", "propellerads.", "adsterra.",
    "hilltopads.", "tsyndicate.", "onclick", "magsrv.", "realsrv.", "clksite.",
    "acscdn.", "a-ads.", "adnxs.", "taboola.", "outbrain.", "mgid.", "bet88",
    "8xbet", "okvip", "f8bet", "jun88", "new88", "hi88", "mb66", "789bet",
    "kubet", "shbet", "go88", "sunwin", "rikvip", "fb88", "w88", "188bet",
    "fun88", "bk8", "ae888", "s666", "ee88", "qh88", "mu88", "tk88", "vn88",
    "1xbet", "shopee.", "shope.ee", "lazada.", "vt.tiktok.com", "itunes.apple.com",
    "apps.apple.com", "bit.ly/", "t.me/"
  ];

  function getRootHost(h) {
    const p = String(h || "").toLowerCase().split(".").filter(Boolean);
    if (p.length <= 2) return p.join(".");
    const l2 = p.slice(-2).join(".");
    if (/^(com|net|org|co|gov|edu)\.[a-z]{2}$/.test(l2) && p.length >= 3) return p.slice(-3).join(".");
    return l2;
  }

  function sameSite(h1, h2) {
    if (!h1 || !h2) return true;
    return getRootHost(h1) === getRootHost(h2);
  }

  function isSafeChallengeElement(el) {
    if (!el) return false;
    const sig = ((el.id || "") + " " + (el.className || "") + " " + (el.src || "")).toLowerCase();
    return (
      sig.includes("cloudflare") || sig.includes("turnstile") ||
      sig.includes("recaptcha") || sig.includes("hcaptcha") || sig.includes("disqus")
    );
  }

  function markAdHidden(el) {
    if (!el || el.classList.contains("__ct_ad_hidden__") || isSafeChallengeElement(el)) return;
    if (el.id === "__ct_us_fab__" || el.id === "__ct_us_root__") return;
    if (el.closest && el.closest("#__ct_us_fab__, #__ct_us_root__")) return;
    el.classList.add("__ct_ad_hidden__");
    state.blockedCount++;
    if (typeof state.onBlockedCallback === "function") state.onBlockedCallback();
  }

  function matchesAdUrl(raw) {
    if (!raw) return false;
    const s = String(raw).toLowerCase();
    for (const k of AD_HOST_SNIPPETS) {
      if (s.includes(k)) return true;
    }
    return /\/(ads?|banner|popunder|aff|sponsor)(\/|\?|_|-|$)/.test(s);
  }

  function sweepVisualAds() {
    if (!state.adBlock || !document.body) return;
    try {
      for (const token of state.zappedTokens) {
        if (!token) continue;
        if (token.startsWith("img:")) {
          const needle = token.slice(4);
          document.querySelectorAll("img").forEach((im) => {
            if ((im.currentSrc || im.src || "").includes(needle)) markAdHidden(im.closest("a") || im);
          });
        } else {
          try { document.querySelectorAll(token).forEach(markAdHidden); } catch (e) {}
        }
      }

      document.querySelectorAll("iframe, ins.adsbygoogle").forEach((ifr) => {
        if (ifr.classList.contains("__ct_ad_hidden__") || isSafeChallengeElement(ifr)) return;
        const src = ifr.getAttribute("src") || ifr.src || "";
        if (!src || src === "about:blank" || matchesAdUrl(src)) {
          markAdHidden(ifr);
          return;
        }
        try {
          const u = new URL(src, location.href);
          if (!sameSite(u.hostname, location.hostname) && ifr.getBoundingClientRect().height < 380) {
            markAdHidden(ifr);
          }
        } catch (e) {}
      });

      document.querySelectorAll("a[href], a[data-ct-blocked-href]").forEach((a) => {
        if (a.classList.contains("__ct_ad_hidden__")) return;
        const href = a.getAttribute("data-ct-blocked-href") || a.getAttribute("href") || a.href || "";
        if (!href || href.startsWith("#") || href.startsWith("javascript:")) return;
        let isExternal = false;
        try { isExternal = !sameSite(new URL(href, location.href).hostname, location.hostname); } catch (e) {}
        if ((isExternal || matchesAdUrl(href)) && a.querySelector("img, video, picture, canvas")) {
          markAdHidden(a);
        }
      });

      document.querySelectorAll("img").forEach((im) => {
        if (im.classList.contains("__ct_ad_hidden__")) return;
        const src = (im.currentSrc || im.src || "").toLowerCase();
        const r = im.getBoundingClientRect();
        const w = r.width || im.naturalWidth || 0;
        const h = r.height || im.naturalHeight || 0;
        if (matchesAdUrl(src)) { markAdHidden(im.closest("a") || im); return; }
        if ((src.includes(".gif") || src.startsWith("data:image/gif")) && w >= 200 && h >= 25 && h <= 265 && w >= h * 1.9) {
          markAdHidden(im.closest("a") || im);
        }
      });

      document.querySelectorAll("video").forEach((vid) => {
        if (!vid.classList.contains("__ct_ad_hidden__") && (vid.autoplay || vid.loop || vid.muted) && vid.getBoundingClientRect().height < 320) {
          markAdHidden(vid.closest("a") || vid);
        }
      });

      document.querySelectorAll("div, aside, section").forEach((el) => {
        if (el.classList.contains("__ct_ad_hidden__") || isSafeChallengeElement(el)) return;
        if (el.id === "__ct_us_fab__" || el.id === "__ct_us_root__") return;
        if (el.closest && el.closest("#__ct_us_fab__, #__ct_us_root__, nav, header")) return;
        const st = window.getComputedStyle(el);
        if (st.position !== "fixed" && st.position !== "sticky") return;
        const r = el.getBoundingClientRect();
        const z = parseInt(st.zIndex, 10) || 0;
        const tallImgs = Array.from(el.querySelectorAll("img")).filter((i) => i.getBoundingClientRect().height > 320);
        if (tallImgs.length >= 2) return;

        const hasExternalOrGif = Array.from(el.querySelectorAll("a[href], img, video, iframe")).some((node) => {
          if (node.tagName === "IFRAME" || node.tagName === "VIDEO") return true;
          if (node.tagName === "IMG") {
            const s = (node.currentSrc || node.src || "").toLowerCase();
            return s.includes(".gif") || matchesAdUrl(s);
          }
          if (node.tagName === "A") {
            const h = node.getAttribute("href") || node.href || "";
            if (matchesAdUrl(h)) return true;
            try { return !sameSite(new URL(h, location.href).hostname, location.hostname); } catch (e) { return false; }
          }
          return false;
        });

        if (hasExternalOrGif && (r.height < 360 || z >= 99)) {
          markAdHidden(el);
          if (document.body && window.getComputedStyle(document.body).overflow === "hidden") {
            document.body.style.setProperty("overflow", "auto", "important");
          }
        }
      });
    } catch (e) {}
  }

  // =========================================================================
  // TẦNG 3: GIAO DIỆN & BỘ DỊCH CUỐN CHIẾU TỐC ĐỘ CAO (CHỐNG LỖI 429)
  // =========================================================================

  function onDOMReady(fn) {
    if (document.readyState === "interactive" || document.readyState === "complete") fn();
    else document.addEventListener("DOMContentLoaded", fn, { once: true });
  }

  onDOMReady(initComicTranslatorUI);

  function initComicTranslatorUI() {
    if (document.getElementById("__ct_us_fab__")) return;
    syncAdBlockFlagToDOM();

    try {
      if (!document.getElementById("__ct_gfonts__")) {
        const link = document.createElement("link");
        link.id = "__ct_gfonts__";
        link.rel = "stylesheet";
        link.href =
          "https://fonts.googleapis.com/css2?family=Be+Vietnam+Pro:wght@500;700&family=Mali:wght@500;700&family=Patrick+Hand&display=swap";
        (document.head || document.documentElement).appendChild(link);
      }
    } catch (e) {}

    const styleEl = document.createElement("style");
    styleEl.textContent = `
      html.__ct_adblock_active__ .__ct_ad_hidden__ {
        display: none !important;
        visibility: hidden !important;
        opacity: 0 !important;
        pointer-events: none !important;
        max-height: 0 !important;
        overflow: hidden !important;
      }
      #__ct_zap_banner__ {
        position: fixed !important;
        top: 12px !important; left: 50% !important;
        transform: translateX(-50%) !important;
        background: #dc2626 !important; color: #fff !important;
        font: 700 13px/1.3 -apple-system, sans-serif !important;
        padding: 9px 16px !important; border-radius: 999px !important;
        box-shadow: 0 6px 20px rgba(0,0,0,0.4) !important;
        z-index: 2147483647 !important; display: none;
      }
      #__ct_zap_banner__.show { display: block !important; }
      #__ct_us_root__ {
        position: absolute !important; top: 0 !important; left: 0 !important;
        width: 0 !important; height: 0 !important;
        overflow: visible !important; pointer-events: none !important;
        z-index: 2147483500 !important;
      }
      .__ct_us_layer__ {
        position: absolute !important; pointer-events: none !important; overflow: visible !important;
      }
      .__ct_us_layer__.ct-hide { opacity: 0 !important; pointer-events: none !important; }
      .__ct_us_bubble__ {
        position: absolute !important;
        transform: translate(-50%, -50%) !important;
        box-sizing: border-box !important;
        display: flex !important; align-items: center !important; justify-content: center !important;
        text-align: center !important; line-height: 1.15 !important;
        padding: 2px 4px !important; border-radius: 7px !important;
        box-shadow: 0 1px 3px rgba(0,0,0,0.18) !important;
        pointer-events: auto !important; cursor: pointer !important;
        overflow: visible !important; word-break: break-word !important; overflow-wrap: anywhere !important;
        user-select: none !important; -webkit-user-select: none !important;
        transition: opacity 0.14s ease !important;
      }
      .__ct_us_bubble__.ct-peek { opacity: 0.05 !important; }
      .__ct_us_txt__ {
        display: block !important; width: 100% !important;
        text-align: center !important; line-height: 1.15 !important;
        word-break: break-word !important; overflow-wrap: anywhere !important;
      }
      .__ct_us_badge__ {
        position: absolute !important; top: 8px !important; right: 8px !important;
        background: rgba(15, 23, 42, 0.85) !important; color: #fff !important;
        font: 600 11px/1.3 -apple-system, sans-serif !important;
        padding: 4px 10px !important; border-radius: 999px !important;
        pointer-events: auto !important; z-index: 5 !important;
      }
      #__ct_us_fab__ {
        position: fixed !important; right: 10px !important; bottom: 20px !important;
        z-index: 2147483646 !important;
        font-family: -apple-system, BlinkMacSystemFont, sans-serif !important;
        display: flex !important; flex-direction: column !important; align-items: flex-end !important; gap: 8px !important;
      }
      #__ct_us_pill__ {
        background: rgba(37, 99, 235, 0.94) !important; color: #fff !important;
        border: 1px solid rgba(255,255,255,0.3) !important; border-radius: 999px !important;
        padding: 8px 13px !important; font: 700 12.5px/1 -apple-system, sans-serif !important;
        box-shadow: 0 4px 14px rgba(0,0,0,0.3) !important;
        backdrop-filter: blur(8px) !important; -webkit-backdrop-filter: blur(8px) !important;
        cursor: pointer !important; touch-action: none !important;
      }
      #__ct_us_bar__ {
        display: none;
        background: rgba(15, 23, 42, 0.96) !important; color: #fff !important;
        border: 1px solid rgba(255,255,255,0.18) !important; border-radius: 15px !important;
        padding: 11px !important; box-shadow: 0 10px 30px rgba(0,0,0,0.45) !important;
        backdrop-filter: blur(12px) !important; -webkit-backdrop-filter: blur(12px) !important;
        width: 294px !important; max-height: 82vh !important; overflow-y: auto !important; font-size: 12px !important;
      }
      #__ct_us_bar__.open { display: block !important; }
      .__ct_row__ {
        display: flex !important; align-items: center !important; justify-content: space-between !important;
        gap: 6px !important; margin-bottom: 8px !important;
      }
      .__ct_row__:last-child { margin-bottom: 0 !important; }
      .__ct_btn__ {
        background: #2563eb !important; color: #fff !important; border: none !important;
        border-radius: 8px !important; padding: 8px 8px !important;
        font: 600 11.5px/1.15 -apple-system, sans-serif !important;
        cursor: pointer !important; flex: 1 !important; text-align: center !important;
      }
      .__ct_btn__.sec { background: rgba(255,255,255,0.14) !important; }
      .__ct_btn__.active { background: #16a34a !important; }
      .__ct_btn__.shield-on { background: #0d9488 !important; }
      .__ct_btn__.zap { background: #dc2626 !important; }
      .__ct_btn__.turbo { background: #d97706 !important; }
      .__ct_step_btn__ {
        background: rgba(255,255,255,0.18) !important; color: #fff !important; border: none !important;
        border-radius: 7px !important; width: 30px !important; height: 27px !important;
        font: 700 15px/1 -apple-system, sans-serif !important; cursor: pointer !important;
      }
      .__ct_select__, .__ct_input__ {
        background: rgba(255,255,255,0.13) !important; color: #fff !important;
        border: 1px solid rgba(255,255,255,0.22) !important; border-radius: 8px !important;
        padding: 6px 8px !important; font: 500 12px/1.2 -apple-system, sans-serif !important;
        width: 100% !important; box-sizing: border-box !important;
      }
    `;
    (document.head || document.documentElement).appendChild(styleEl);

    const zapBanner = document.createElement("div");
    zapBanner.id = "__ct_zap_banner__";
    zapBanner.textContent = "🎯 Chạm vào banner quảng cáo bất kỳ để xóa vĩnh viễn (Chạm vào đây để thoát)";
    document.documentElement.appendChild(zapBanner);

    const rootLayer = document.createElement("div");
    rootLayer.id = "__ct_us_root__";
    document.documentElement.appendChild(rootLayer);
    state.rootLayer = rootLayer;

    const fab = document.createElement("div");
    fab.id = "__ct_us_fab__";
    fab.innerHTML = `
      <div id="__ct_us_bar__">
        <div class="__ct_row__">
          <span style="font-weight:700; white-space:nowrap">Ngôn ngữ:</span>
          <select id="__ct_lang_sel__" class="__ct_select__">
            <option value="auto">Tự động (Anh/Trung/Hàn/Nhật)</option>
            <option value="chs">Trung (Giản thể)</option>
            <option value="cht">Trung (Phồn thể)</option>
            <option value="kor">Hàn (Manhwa)</option>
            <option value="jpn_v">Nhật (Manga dọc)</option>
            <option value="jpn">Nhật (Chữ ngang)</option>
            <option value="eng">Anh (Comic)</option>
          </select>
        </div>

        <div class="__ct_row__">
          <button id="__ct_auto_btn__" class="__ct_btn__">⚡ Tự cuộn: BẬT</button>
          <button id="__ct_all_btn__" class="__ct_btn__">⏩ Dịch cả trang</button>
        </div>

        <div class="__ct_row__">
          <button id="__ct_ad_btn__" class="__ct_btn__ shield-on">🛡 Chặn QC & Tab: BẬT</button>
          <button id="__ct_zap_btn__" class="__ct_btn__ sec" style="flex:0.65 !important">🎯 Chỉ xóa QC</button>
        </div>

        <div class="__ct_row__">
          <button id="__ct_eye_btn__" class="__ct_btn__ sec">👁 Ẩn/Hiện</button>
          <button id="__ct_re_btn__" class="__ct_btn__ sec">🔄 Dịch lại</button>
          <button id="__ct_adv_btn__" class="__ct_btn__ turbo">🚀 Tăng tốc Key</button>
        </div>

        <div id="__ct_adv_box__" style="display:none; margin-top:8px; padding:8px; border-radius:10px; background:rgba(255,255,255,0.06); border:1px solid rgba(251,191,36,0.35)">
          <div style="color:#fde68a; font-size:11px; line-height:1.35; margin-bottom:6px">
            <b>Tại sao mặc định bị chậm?</b> Key dùng chung miễn phí chỉ cho 10 lượt/phút nên dễ nghẽn (429). Dán <b>1 trong 3 Key miễn phí</b> dưới đây để mở khóa <b>3 luồng siêu tốc (&lt;0.8s/trang, không bao giờ lỗi)</b>:
          </div>
          <div style="margin-bottom:3px; color:#cbd5e1; font-size:11px">1. <b>Groq Key</b> (Siêu nhanh 0.5s - console.groq.com/keys):</div>
          <input id="__ct_groq_inp__" class="__ct_input__" type="password" placeholder="gsk_... (Khuyên dùng - Miễn phí)" />
          <div style="margin:6px 0 3px; color:#cbd5e1; font-size:11px">2. <b>Gemini Key</b> (Dịch mượt - aistudio.google.com/apikey):</div>
          <input id="__ct_gem_inp__" class="__ct_input__" type="password" placeholder="AIzaSy... (Miễn phí)" />
          <div style="margin:6px 0 3px; color:#cbd5e1; font-size:11px">3. <b>OCR.space Key</b> (25.000 trang/tháng - ocr.space/ocrapi/freekey):</div>
          <input id="__ct_ocr_inp__" class="__ct_input__" type="text" placeholder="K8... (Nhận qua email trong 15 giây)" />
          <button id="__ct_unzap_btn__" class="__ct_btn__ sec" style="margin-top:8px; width:100%">Khôi phục các mục đã bấm xóa tay</button>
        </div>

        <div style="margin-top:8px; padding-top:8px; border-top:1px solid rgba(255,255,255,0.15)">
          <div class="__ct_row__">
            <span style="font-weight:600; white-space:nowrap">Font chữ:</span>
            <select id="__ct_font_sel__" class="__ct_select__">
              <option value="comic_hand">Viết tay Truyện tranh</option>
              <option value="comic_round">Tròn mềm Webtoon</option>
              <option value="modern_vn">Hiện đại rõ nét</option>
              <option value="condensed">Chữ hẹp (Nhét câu dài)</option>
              <option value="ios_sf">Mặc định iPhone (SF)</option>
              <option value="serif_ancient">Cổ trang / Tiên hiệp</option>
            </select>
          </div>

          <div class="__ct_row__">
            <span>Cỡ chữ: <b id="__ct_fs_lbl__">95%</b></span>
            <div style="display:flex; align-items:center; gap:5px">
              <button id="__ct_fs_dec__" class="__ct_step_btn__">−</button>
              <button id="__ct_fs_inc__" class="__ct_step_btn__">+</button>
              <button id="__ct_bold_btn__" class="__ct_step_btn__" style="width:38px !important; font-size:12px !important">Đậm</button>
            </div>
          </div>

          <div class="__ct_row__">
            <span>Giới hạn chữ to nhất: <b id="__ct_max_lbl__">15px</b></span>
            <div style="display:flex; align-items:center; gap:5px">
              <button id="__ct_max_dec__" class="__ct_step_btn__">−</button>
              <button id="__ct_max_inc__" class="__ct_step_btn__">+</button>
            </div>
          </div>
        </div>

        <div id="__ct_status_txt__" style="margin-top:7px; color:#93c5fd; font-size:11px; line-height:1.3">
          Sẵn sàng dịch cuốn chiếu!
        </div>
      </div>
      <button id="__ct_us_pill__">🇻🇳 Tự dịch</button>
    `;
    document.documentElement.appendChild(fab);

    const barEl = document.getElementById("__ct_us_bar__");
    const pillEl = document.getElementById("__ct_us_pill__");
    const langSel = document.getElementById("__ct_lang_sel__");
    const fontSel = document.getElementById("__ct_font_sel__");
    const autoBtn = document.getElementById("__ct_auto_btn__");
    const allBtn = document.getElementById("__ct_all_btn__");
    const adBtn = document.getElementById("__ct_ad_btn__");
    const zapBtn = document.getElementById("__ct_zap_btn__");
    const unzapBtn = document.getElementById("__ct_unzap_btn__");
    const eyeBtn = document.getElementById("__ct_eye_btn__");
    const reBtn = document.getElementById("__ct_re_btn__");
    const advBtn = document.getElementById("__ct_adv_btn__");
    const advBox = document.getElementById("__ct_adv_box__");
    const fsLbl = document.getElementById("__ct_fs_lbl__");
    const fsDec = document.getElementById("__ct_fs_dec__");
    const fsInc = document.getElementById("__ct_fs_inc__");
    const boldBtn = document.getElementById("__ct_bold_btn__");
    const maxLbl = document.getElementById("__ct_max_lbl__");
    const maxDec = document.getElementById("__ct_max_dec__");
    const maxInc = document.getElementById("__ct_max_inc__");
    const groqInp = document.getElementById("__ct_groq_inp__");
    const gemInp = document.getElementById("__ct_gem_inp__");
    const ocrInp = document.getElementById("__ct_ocr_inp__");
    const statusTxt = document.getElementById("__ct_status_txt__");

    // Nếu chưa có key riêng nào, mở sẵn hộp gợi ý lần đầu khi bấm vào bảng
    if (!hasPersonalKey()) {
      state.advOpen = true;
      advBox.style.display = "block";
    }

    function updateAdBtnLabel() {
      adBtn.classList.toggle("shield-on", state.adBlock);
      adBtn.classList.toggle("sec", !state.adBlock);
      if (state.adBlock) {
        const suffix = state.blockedCount > 0 ? ` (${state.blockedCount})` : "";
        adBtn.textContent = `🛡 Chặn QC & Tab: BẬT${suffix}`;
      } else {
        adBtn.textContent = "🛡 Chặn QC & Tab: TẮT";
      }
    }
    state.onBlockedCallback = updateAdBtnLabel;

    function refreshControlUI() {
      langSel.value = LANG_MAP[state.langKey] ? state.langKey : "auto";
      fontSel.value = FONT_MAP[state.fontKey] ? state.fontKey : "comic_hand";
      fsLbl.textContent = Math.round(state.fontScale * 100) + "%";
      maxLbl.textContent = Math.round(state.maxFontPx) + "px";
      autoBtn.classList.toggle("active", state.autoScroll);
      autoBtn.textContent = state.autoScroll ? "⚡ Tự cuộn: BẬT" : "⚡ Tự cuộn: TẮT";
      boldBtn.style.background = state.boldText ? "#2563eb" : "rgba(255,255,255,0.14)";
      zapBtn.classList.toggle("zap", state.zapMode);
      zapBanner.classList.toggle("show", state.zapMode);
      advBtn.classList.toggle("turbo", !hasPersonalKey());
      advBtn.classList.toggle("active", hasPersonalKey());
      advBtn.textContent = hasPersonalKey() ? "🚀 Turbo: BẬT" : "🚀 Tăng tốc";
      groqInp.value = state.groqKey;
      gemInp.value = state.geminiKey;
      ocrInp.value = state.ocrKey;
      updateAdBtnLabel();
    }
    refreshControlUI();

    function updatePillBadge() {
      const pending = state.queue.length + state.inflight;
      if (pending > 0) {
        pillEl.textContent = `🇻🇳 Đang dịch (${pending})`;
      } else {
        pillEl.textContent = state.autoScroll ? "🇻🇳 Tự dịch" : "🇻🇳 Dịch";
      }
    }

    function setStatus(msg) {
      statusTxt.textContent = msg;
      updatePillBadge();
    }

    (function makePillDraggable() {
      let startY = 0, startBottom = 20, moved = false;
      pillEl.addEventListener("touchstart", (e) => {
        if (!e.touches || !e.touches[0]) return;
        startY = e.touches[0].clientY;
        startBottom = parseInt(fab.style.bottom || "20", 10) || 20;
        moved = false;
      }, { passive: true });
      pillEl.addEventListener("touchmove", (e) => {
        if (!e.touches || !e.touches[0]) return;
        const dy = startY - e.touches[0].clientY;
        if (Math.abs(dy) > 8) moved = true;
        if (moved) {
          fab.style.bottom = Math.max(10, Math.min(window.innerHeight - 70, startBottom + dy)) + "px";
        }
      }, { passive: true });
      pillEl.addEventListener("click", () => {
        if (moved) { moved = false; return; }
        state.panelOpen = !state.panelOpen;
        barEl.classList.toggle("open", state.panelOpen);
      });
    })();

    zapBtn.addEventListener("click", () => {
      state.zapMode = !state.zapMode;
      if (state.zapMode) {
        state.panelOpen = false;
        barEl.classList.remove("open");
      }
      refreshControlUI();
    });

    zapBanner.addEventListener("click", (e) => {
      e.stopPropagation();
      state.zapMode = false;
      refreshControlUI();
    });

    window.addEventListener("click", (ev) => {
      if (!state.zapMode) return;
      if (ev.target && ev.target.closest && ev.target.closest("#__ct_us_fab__, #__ct_zap_banner__")) return;
      ev.preventDefault(); ev.stopImmediatePropagation();
      const target = ev.target;
      const container = (target.closest && target.closest("a, iframe")) || target;
      markAdHidden(container);
      let token = "";
      if (target.tagName === "IMG") {
        try {
          const u = new URL(target.currentSrc || target.src, location.href);
          const segs = u.pathname.split("/").filter(Boolean);
          if (segs.length > 0) token = "img:" + segs.slice(-2).join("/");
        } catch (e) {}
      }
      if (!token && container.id) token = "#" + CSS.escape(container.id);
      if (token && !state.zappedTokens.includes(token)) {
        state.zappedTokens.push(token);
        savePref(hostKey, state.zappedTokens);
      }
    }, true);

    unzapBtn.addEventListener("click", () => {
      state.zappedTokens = [];
      savePref(hostKey, []);
      document.querySelectorAll(".__ct_ad_hidden__").forEach((el) => el.classList.remove("__ct_ad_hidden__"));
      sweepVisualAds();
      setStatus("Đã khôi phục các mục xóa tay.");
    });

    adBtn.addEventListener("click", () => {
      state.adBlock = !state.adBlock;
      savePref("adBlock", state.adBlock);
      syncAdBlockFlagToDOM();
      if (state.adBlock) sweepVisualAds();
      refreshControlUI();
    });

    langSel.addEventListener("change", () => {
      state.langKey = langSel.value;
      savePref("langKey", state.langKey);
      retranslateAll();
    });

    fontSel.addEventListener("change", () => {
      state.fontKey = fontSel.value;
      savePref("fontKey", state.fontKey);
      applyTypographyToAllBubbles();
    });

    fsDec.addEventListener("click", () => {
      state.fontScale = Math.max(0.45, Math.round((state.fontScale - 0.08) * 100) / 100);
      savePref("fontScale", state.fontScale);
      refreshControlUI(); applyTypographyToAllBubbles();
    });

    fsInc.addEventListener("click", () => {
      state.fontScale = Math.min(1.65, Math.round((state.fontScale + 0.08) * 100) / 100);
      savePref("fontScale", state.fontScale);
      refreshControlUI(); applyTypographyToAllBubbles();
    });

    boldBtn.addEventListener("click", () => {
      state.boldText = !state.boldText;
      savePref("boldText", state.boldText);
      refreshControlUI(); applyTypographyToAllBubbles();
    });

    maxDec.addEventListener("click", () => {
      state.maxFontPx = Math.max(9, state.maxFontPx - 1);
      savePref("maxFontPx", state.maxFontPx);
      refreshControlUI(); applyTypographyToAllBubbles();
    });

    maxInc.addEventListener("click", () => {
      state.maxFontPx = Math.min(28, state.maxFontPx + 1);
      savePref("maxFontPx", state.maxFontPx);
      refreshControlUI(); applyTypographyToAllBubbles();
    });

    autoBtn.addEventListener("click", () => {
      state.autoScroll = !state.autoScroll;
      savePref("autoScroll", state.autoScroll);
      refreshControlUI(); updatePillBadge();
      if (state.autoScroll) scanAndEnqueueLookahead();
    });

    allBtn.addEventListener("click", () => translateEntirePageNow());

    eyeBtn.addEventListener("click", () => {
      state.overlaysVisible = !state.overlaysVisible;
      state.tracked.forEach((rec) => {
        if (rec.layerEl) rec.layerEl.classList.toggle("ct-hide", !state.overlaysVisible);
      });
    });

    reBtn.addEventListener("click", () => retranslateAll());

    advBtn.addEventListener("click", () => {
      state.advOpen = !state.advOpen;
      advBox.style.display = state.advOpen ? "block" : "none";
    });

    groqInp.addEventListener("change", () => {
      state.groqKey = groqInp.value.trim();
      savePref("groqKey", state.groqKey);
      refreshControlUI();
      setStatus("Đã lưu Groq Key siêu tốc! Bấm Dịch lại để trải nghiệm.");
      pump();
    });

    gemInp.addEventListener("change", () => {
      state.geminiKey = gemInp.value.trim();
      savePref("geminiKey", state.geminiKey);
      refreshControlUI();
      setStatus("Đã lưu Gemini Key siêu tốc!");
      pump();
    });

    ocrInp.addEventListener("change", () => {
      state.ocrKey = ocrInp.value.trim();
      savePref("ocrKey", state.ocrKey);
      refreshControlUI();
      setStatus("Đã lưu OCR.space Key riêng (25.000 trang/tháng)!");
      pump();
    });

    // --- Tiện ích bất đồng bộ & Tự động Retry khi nghẽn mạng / 429 ---
    const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

    function gmRequest(opts) {
      return new Promise((resolve, reject) => {
        if (typeof GM_xmlhttpRequest !== "function") {
          fetch(opts.url, { method: opts.method || "GET", headers: opts.headers, body: opts.data })
            .then(async (r) => {
              if (opts.responseType === "blob") resolve({ status: r.status, response: await r.blob() });
              else if (opts.responseType === "arraybuffer") resolve({ status: r.status, response: await r.arrayBuffer() });
              else resolve({ status: r.status, responseText: await r.text() });
            })
            .catch(reject);
          return;
        }
        GM_xmlhttpRequest({
          method: opts.method || "GET",
          url: opts.url,
          headers: opts.headers || {},
          data: opts.data,
          responseType: opts.responseType,
          timeout: opts.timeout || 22000,
          onload: (res) => resolve(res),
          onerror: (err) => reject(new Error((err && err.error) || "Lỗi kết nối")),
          ontimeout: () => reject(new Error("Mạng phản hồi chậm"))
        });
      });
    }

    async function withRetry(taskFn, maxRetries, onRetryMsg) {
      let lastErr;
      for (let attempt = 0; attempt <= maxRetries; attempt++) {
        try {
          return await taskFn();
        } catch (err) {
          lastErr = err;
          if (attempt < maxRetries) {
            const waitMs = (attempt + 1) * (hasPersonalKey() ? 900 : 2400);
            if (onRetryMsg) onRetryMsg(attempt + 1, err);
            await sleep(waitMs);
          }
        }
      }
      throw lastErr;
    }

    function blobToImage(blob) {
      return new Promise((resolve, reject) => {
        const url = URL.createObjectURL(blob);
        const im = new Image();
        im.onload = () => { URL.revokeObjectURL(url); resolve(im); };
        im.onerror = () => { URL.revokeObjectURL(url); reject(new Error("Lỗi giải mã ảnh")); };
        im.src = url;
      });
    }

    async function loadCleanBitmapImage(img) {
      try {
        const tc = document.createElement("canvas");
        tc.width = 2; tc.height = 2;
        tc.getContext("2d").drawImage(img, 0, 0, 2, 2);
        tc.toDataURL("image/jpeg", 0.5);
        return img;
      } catch (e) {}

      const imgUrl = img.currentSrc || img.src;

      try {
        const corsImg = await new Promise((resolve, reject) => {
          const im = new Image();
          im.crossOrigin = "anonymous";
          im.onload = () => resolve(im);
          im.onerror = reject;
          im.src = imgUrl;
        });
        const tc = document.createElement("canvas");
        tc.width = 2; tc.height = 2;
        tc.getContext("2d").drawImage(corsImg, 0, 0, 2, 2);
        tc.toDataURL("image/jpeg", 0.5);
        return corsImg;
      } catch (e) {}

      return await withRetry(async () => {
        const resBlob = await gmRequest({
          url: imgUrl,
          responseType: "blob",
          headers: { Referer: location.href }
        });
        if (resBlob && resBlob.response instanceof Blob && resBlob.response.size > 0) {
          return await blobToImage(resBlob.response);
        }
        if (resBlob && resBlob.response instanceof ArrayBuffer && resBlob.response.byteLength > 0) {
          return await blobToImage(new Blob([resBlob.response]));
        }
        const resBuf = await gmRequest({
          url: imgUrl,
          responseType: "arraybuffer",
          headers: { Referer: location.href }
        });
        if (resBuf && resBuf.response) {
          const blob = resBuf.response instanceof Blob ? resBuf.response : new Blob([resBuf.response]);
          return await blobToImage(blob);
        }
        throw new Error("Không tải được ảnh gốc");
      }, 2);
    }

    // --- Tối ưu kích thước lát cắt (rộng ~780px, cao ~1650px -> nhẹ hơn 2.5 lần, ít lát cắt hơn 40%!) ---
    function computeSlices(w, h) {
      if (h <= w * 2.15) return [{ y: 0, h: h }];
      const sliceH = Math.min(1680, Math.max(1050, Math.round(w * 1.95)));
      const overlap = Math.min(150, Math.max(80, Math.round(w * 0.12)));
      const step = Math.max(550, sliceH - overlap);
      const slices = [];
      for (let y = 0; y < h; ) {
        if (h - y <= sliceH) {
          const adjY = Math.max(0, h - sliceH);
          if (!slices.length || slices[slices.length - 1].y !== adjY) {
            slices.push({ y: adjY, h: h - adjY });
          }
          break;
        }
        slices.push({ y, h: sliceH });
        y += step;
      }
      return slices;
    }

    // Bỏ qua ngay lập tức (0.002s) các lát cắt chỉ toàn khoảng trắng hoặc nền đen chuyển cảnh của Manhwa/Webtoon!
    function sliceHasHighContrastDetails(ctx, w, h) {
      try {
        const data = ctx.getImageData(0, 0, w, h).data;
        const strideX = Math.max(4, Math.floor(w / 48));
        const strideY = Math.max(4, Math.floor(h / 72));
        let sharpTransitions = 0;
        for (let y = strideY; y < h - strideY; y += strideY) {
          let prevLum = -1;
          for (let x = strideX; x < w - strideX; x += strideX) {
            const idx = (y * w + x) * 4;
            const lum = (data[idx] * 2 + data[idx + 1] * 5 + data[idx + 2]) >> 3;
            if (prevLum >= 0 && Math.abs(lum - prevLum) > 55) {
              sharpTransitions++;
              if (sharpTransitions >= 14) return true;
            }
            prevLum = lum;
          }
        }
        return false;
      } catch (e) {
        return true;
      }
    }

    function sampleAndExpandBox(ctx, minX, minY, maxX, maxY, cw, ch) {
      let bg = "rgba(255,255,255,0.97)";
      let fg = "#111111";
      let baseLum = 1.0;

      try {
        const sx = Math.max(0, Math.min(cw - 1, Math.floor(minX)));
        const sy = Math.max(0, Math.min(ch - 1, Math.floor(minY)));
        const ex = Math.max(0, Math.min(cw - 1, Math.floor(maxX)));
        const ey = Math.max(0, Math.min(ch - 1, Math.floor(maxY)));
        const pts = [
          [sx, sy], [ex, sy], [sx, ey], [ex, ey],
          [Math.floor((sx + ex) / 2), sy], [Math.floor((sx + ex) / 2), ey],
          [sx, Math.floor((sy + ey) / 2)], [ex, Math.floor((sy + ey) / 2)]
        ];
        const samples = pts.map(([px, py]) => {
          const d = ctx.getImageData(px, py, 1, 1).data;
          const lum = (0.299 * d[0] + 0.587 * d[1] + 0.114 * d[2]) / 255;
          return { r: d[0], g: d[1], b: d[2], lum };
        }).sort((a, b) => a.lum - b.lum);

        const pick = samples[Math.min(samples.length - 1, Math.floor(samples.length * 0.68))];
        baseLum = pick.lum;
        if (pick.lum >= 0.72) {
          bg = "rgba(255,255,255,0.97)"; fg = "#111111";
        } else if (pick.lum <= 0.34) {
          bg = `rgba(${pick.r},${pick.g},${pick.b},0.96)`; fg = "#FFFFFF";
        } else {
          bg = `rgba(${pick.r},${pick.g},${pick.b},0.96)`; fg = pick.lum > 0.52 ? "#111111" : "#FFFFFF";
        }

        if (baseLum >= 0.72) {
          const bw = ex - sx, bh = ey - sy;
          const maxExpandX = Math.min(32, Math.max(10, Math.round(bw * 0.24)));
          const maxExpandY = Math.min(20, Math.max(6, Math.round(bh * 0.18)));
          const midY = Math.floor((sy + ey) / 2), midX = Math.floor((sx + ex) / 2);

          const isWhite = (px, py) => {
            if (px < 0 || py < 0 || px >= cw || py >= ch) return false;
            const p = ctx.getImageData(px, py, 1, 1).data;
            return (0.299 * p[0] + 0.587 * p[1] + 0.114 * p[2]) / 255 > 0.74;
          };

          let leftGrow = 0, rightGrow = 0, topGrow = 0, botGrow = 0;
          for (let d = 4; d <= maxExpandX; d += 4) { if (isWhite(sx - d, midY)) leftGrow = d; else break; }
          for (let d = 4; d <= maxExpandX; d += 4) { if (isWhite(ex + d, midY)) rightGrow = d; else break; }
          for (let d = 3; d <= maxExpandY; d += 3) { if (isWhite(midX, sy - d)) topGrow = d; else break; }
          for (let d = 3; d <= maxExpandY; d += 3) { if (isWhite(midX, ey + d)) botGrow = d; else break; }

          minX = Math.max(0, minX - Math.max(4, leftGrow - 3));
          maxX = Math.min(cw, maxX + Math.max(4, rightGrow - 3));
          minY = Math.max(0, minY - Math.max(3, topGrow - 2));
          maxY = Math.min(ch, maxY + Math.max(3, botGrow - 2));
        } else {
          minX = Math.max(0, minX - 4); maxX = Math.min(cw, maxX + 4);
          minY = Math.max(0, minY - 3); maxY = Math.min(ch, maxY + 3);
        }
      } catch (e) {}

      return { minX, minY, maxX, maxY, bg, fg };
    }

    function hasMeaningfulScript(s) {
      return /[\p{L}\u3040-\u30ff\u3400-\u9fff\uac00-\ud7af]/u.test(s);
    }

    function isDenseCJK(s) {
      return /[\u3040-\u30ff\u3400-\u9fff]/.test(s);
    }

    function groupSliceLinesToBubbles(lines, preferVert, sliceY, fullW, fullH, sliceCtx, sliceH) {
      const n = lines.length;
      if (!n) return [];
      const parent = Array.from({ length: n }, (_, i) => i);
      const find = (x) => (parent[x] === x ? x : (parent[x] = find(parent[x])));
      const unite = (a, b) => { parent[find(a)] = find(b); };

      for (let i = 0; i < n; i++) {
        for (let j = i + 1; j < n; j++) {
          const a = lines[i], b = lines[j];
          const aVert = preferVert || (a.h > a.w * 1.45 && a.text.length >= 2);
          const bVert = preferVert || (b.h > b.w * 1.45 && b.text.length >= 2);

          if (aVert && bVert) {
            if (Math.min(a.w, b.w) / Math.max(a.w, b.w) < 0.42) continue;
            const hGap = Math.max(0, Math.max(a.x, b.x) - Math.min(a.x + a.w, b.x + b.w));
            const vOverlap = Math.min(a.y + a.h, b.y + b.h) - Math.max(a.y, b.y);
            if (hGap <= Math.max(a.w, b.w) * 1.15 && vOverlap > Math.min(a.h, b.h) * 0.24) unite(i, j);
          } else if (!aVert && !bVert) {
            if (Math.min(a.h, b.h) / Math.max(a.h, b.h) < 0.45) continue;
            const vGap = Math.max(0, Math.max(a.y, b.y) - Math.min(a.y + a.h, b.y + b.h));
            const hOverlap = Math.min(a.x + a.w, b.x + b.w) - Math.max(a.x, b.x);
            const cDist = Math.abs((a.x + a.w / 2) - (b.x + b.w / 2));
            if (vGap <= Math.max(a.h, b.h) * 0.95 && (hOverlap > Math.min(a.w, b.w) * 0.22 || cDist < Math.max(a.w, b.w) * 0.55)) {
              unite(i, j);
            }
          }
        }
      }

      const groups = new Map();
      for (let i = 0; i < n; i++) {
        const r = find(i);
        if (!groups.has(r)) groups.set(r, []);
        groups.get(r).push(lines[i]);
      }

      const bubbles = [];
      groups.forEach((arr) => {
        const vertVotes = arr.filter((l) => preferVert || (l.h > l.w * 1.45 && l.text.length >= 2)).length;
        const isVert = vertVotes * 2 > arr.length;
        arr.sort((a, b) => (isVert ? (b.x - a.x) : (a.y - b.y)));

        let combined = "";
        for (const item of arr) {
          if (!combined) combined = item.text;
          else if (isDenseCJK(combined.slice(-1)) && isDenseCJK(item.text[0])) combined += item.text;
          else combined += " " + item.text;
        }
        combined = combined.trim();
        if (!combined) return;

        let minX = arr[0].x, minY = arr[0].y, maxX = arr[0].x + arr[0].w, maxY = arr[0].y + arr[0].h;
        for (const l of arr) {
          minX = Math.min(minX, l.x); minY = Math.min(minY, l.y);
          maxX = Math.max(maxX, l.x + l.w); maxY = Math.max(maxY, l.y + l.h);
        }

        const exp = sampleAndExpandBox(sliceCtx, minX, minY, maxX, maxY, fullW, sliceH);
        const bw = Math.max(18, exp.maxX - exp.minX);
        const bh = Math.max(16, exp.maxY - exp.minY);
        const cx = (exp.minX + exp.maxX) / 2;
        const cy = sliceY + (exp.minY + exp.maxY) / 2;

        bubbles.push({
          normCX: cx / fullW,
          normCY: cy / fullH,
          normW: bw / fullW,
          normH: bh / fullH,
          text: combined,
          bg: exp.bg,
          fg: exp.fg
        });
      });

      return bubbles;
    }

    // --- Gộp TẤT CẢ câu thoại vào 1 request Google Dịch duy nhất (~0.12s thay vì 20 requests lẻ!) ---
    async function translateBatchGoogleGTX(texts, sl) {
      if (!texts.length) return [];
      const results = new Array(texts.length);
      const missingIdx = [];
      const missingLines = [];

      for (let i = 0; i < texts.length; i++) {
        const clean = texts[i].replace(/[\r\n]+/g, " ").trim();
        const ck = sl + "|" + clean;
        if (state.textCache.has(ck)) {
          results[i] = state.textCache.get(ck);
        } else {
          missingIdx.push(i);
          missingLines.push(clean);
        }
      }

      if (!missingLines.length) return results;

      const joinedQuery = missingLines.join("\n");
      const url =
        "https://translate.googleapis.com/translate_a/single?client=gtx&sl=" +
        encodeURIComponent(sl) +
        "&tl=vi&dt=t&q=" +
        encodeURIComponent(joinedQuery);

      const translatedJoined = await withRetry(async () => {
        const res = await gmRequest({ url, timeout: 14000 });
        if (res.status && res.status >= 400) throw new Error("Google Dịch bận (" + res.status + ")");
        const data = JSON.parse(res.responseText);
        if (!Array.isArray(data) || !Array.isArray(data[0])) throw new Error("Lỗi đọc bản dịch");
        return data[0].map((seg) => (Array.isArray(seg) ? seg[0] : "")).join("");
      }, 2);

      const splitLines = translatedJoined.split("\n");
      for (let k = 0; k < missingIdx.length; k++) {
        const origI = missingIdx[k];
        const vi = (splitLines[k] || missingLines[k]).trim() || missingLines[k];
        results[origI] = vi;
        state.textCache.set(sl + "|" + missingLines[k], vi);
      }
      return results;
    }

    // --- Engine 1: Groq Llama-4 Vision (Siêu tốc ~0.5s/lát, miễn phí) ---
    async function processSliceViaGroq(sliceCanvas, langLabel) {
      const dataUrl = sliceCanvas.toDataURL("image/jpeg", 0.74);
      const prompt =
        `Detect every comic speech bubble or narration box (${langLabel}) in this comic image and translate each into concise, natural Vietnamese comic dialogue. ` +
        `Return ONLY a valid JSON object: {"bubbles":[{"box_2d":[ymin,xmin,ymax,xmax],"vi":"Vietnamese text"}]} where coordinates are 0..1000 normalized to the image dimensions. Return {"bubbles":[]} if no text.`;

      return await withRetry(async () => {
        const res = await gmRequest({
          method: "POST",
          url: "https://api.groq.com/openai/v1/chat/completions",
          headers: {
            "Content-Type": "application/json",
            Authorization: "Bearer " + state.groqKey
          },
          data: JSON.stringify({
            model: "meta-llama/llama-4-scout-17b-16e-instruct",
            temperature: 0.15,
            response_format: { type: "json_object" },
            messages: [{
              role: "user",
              content: [
                { type: "text", text: prompt },
                { type: "image_url", image_url: { url: dataUrl } }
              ]
            }]
          })
        });
        if (res.status === 429) throw new Error("Groq 429 đang chờ...");
        const json = JSON.parse(res.responseText);
        if (json.error) throw new Error(json.error.message || "Lỗi Groq Key");
        const content = json?.choices?.[0]?.message?.content || '{"bubbles":[]}';
        const parsed = JSON.parse(content);
        return Array.isArray(parsed.bubbles) ? parsed.bubbles : (Array.isArray(parsed) ? parsed : []);
      }, 2);
    }

    // --- Engine 2: Gemini Flash Vision (~0.8s/lát, miễn phí) ---
    async function processSliceViaGemini(sliceCanvas, langLabel) {
      const dataUrl = sliceCanvas.toDataURL("image/jpeg", 0.76);
      const base64 = dataUrl.split(",")[1];
      const prompt =
        `Detect every comic speech bubble or narration box (${langLabel}) in this comic slice and translate each into concise, natural Vietnamese comic dialogue. ` +
        `Return ONLY a JSON array: [{"box_2d":[ymin,xmin,ymax,xmax],"vi":"Vietnamese text"}] where coordinates are integers 0..1000. Return [] if none.`;

      return await withRetry(async () => {
        const res = await gmRequest({
          method: "POST",
          url: `https://generativelanguage.googleapis.com/v1beta/models/gemini-2.5-flash:generateContent?key=${encodeURIComponent(state.geminiKey)}`,
          headers: { "Content-Type": "application/json" },
          data: JSON.stringify({
            contents: [{
              parts: [
                { text: prompt },
                { inline_data: { mime_type: "image/jpeg", data: base64 } }
              ]
            }],
            generationConfig: { responseMimeType: "application/json", temperature: 0.2 }
          })
        });
        if (res.status === 429) throw new Error("Gemini 429 đang chờ...");
        const json = JSON.parse(res.responseText);
        if (json.error) throw new Error(json.error.message || "Lỗi Gemini Key");
        const rawTxt = json?.candidates?.[0]?.content?.parts?.[0]?.text || "[]";
        const parsed = JSON.parse(rawTxt);
        return Array.isArray(parsed) ? parsed : [];
      }, 2);
    }

    // --- Engine 3: OCR.space Engine 2 (Tự động retry khi key dùng chung dính 429) ---
    async function ocrSliceViaOCRSpace(sliceCanvas, ocrLang) {
      const dataUrl = sliceCanvas.toDataURL("image/jpeg", 0.70);
      const apikey = state.ocrKey || "helloworld";
      const bodyStr =
        "apikey=" + encodeURIComponent(apikey) +
        "&isOverlayRequired=true" +
        "&OCREngine=2" +
        "&scale=true" +
        "&language=" + encodeURIComponent(ocrLang) +
        "&base64Image=" + encodeURIComponent(dataUrl);

      return await withRetry(
        async () => {
          const res = await gmRequest({
            method: "POST",
            url: "https://api.ocr.space/parse/image",
            headers: { "Content-Type": "application/x-www-form-urlencoded" },
            data: bodyStr
          });

          if (res.status === 429) {
            throw new Error("Key mặc định quá tải 10 lượt/phút (429) — hãy dán Key miễn phí vào mục 🚀 Tăng tốc!");
          }

          let json;
          try {
            json = JSON.parse(res.responseText);
          } catch (e) {
            throw new Error("Key dùng chung đang nghẽn (429) — đang tự thử lại...");
          }

          if (json.IsErroredOnProcessing) {
            const errMsg = Array.isArray(json.ErrorMessage) ? json.ErrorMessage.join("; ") : (json.ErrorMessage || "Lỗi OCR");
            throw new Error(errMsg);
          }

          const linesOut = [];
          const parsed = (json.ParsedResults && json.ParsedResults[0]) || null;
          const rawLines = (parsed && parsed.TextOverlay && parsed.TextOverlay.Lines) || [];

          for (const ln of rawLines) {
            const txt = String(ln.LineText || "").trim();
            if (!txt || !hasMeaningfulScript(txt)) continue;
            const words = ln.Words || [];
            if (!words.length) continue;

            let minX = Infinity, minY = Infinity, maxX = -Infinity, maxY = -Infinity;
            for (const w of words) {
              const l = Number(w.Left) || 0, t = Number(w.Top) || 0;
              const wd = Number(w.Width) || 0, ht = Number(w.Height) || 0;
              if (wd <= 0 || ht <= 0) continue;
              minX = Math.min(minX, l); minY = Math.min(minY, t);
              maxX = Math.max(maxX, l + wd); maxY = Math.max(maxY, t + ht);
            }
            if (!isFinite(minX) || (maxX - minX) < 6 || (maxY - minY) < 6) continue;
            linesOut.push({ text: txt, x: minX, y: minY, w: maxX - minX, h: maxY - minY });
          }
          return linesOut;
        },
        3,
        (attempt) => {
          setStatus(`Server miễn phí đang đông, tự động thử lại lần ${attempt}/3 (Dán Key riêng trong 🚀 Tăng tốc để hết chờ)...`);
        }
      );
    }

    // --- DỊCH CUỐN CHIẾU TỪNG LÁT (Lát trên dịch xong hiện chữ ngay lập tức trong <1s, không chờ cuối ảnh!) ---
    async function streamTranslateComicImage(img, rec) {
      const cleanImg = await loadCleanBitmapImage(img);
      const origW = cleanImg.naturalWidth || cleanImg.width;
      const origH = cleanImg.naturalHeight || cleanImg.height;
      // Rộng 780px vừa nét căng cho chữ truyện tranh vừa giảm 60% dung lượng upload
      const scale = origW > 780 ? (780 / origW) : 1.0;
      const fullW = Math.max(60, Math.round(origW * scale));
      const fullH = Math.max(60, Math.round(origH * scale));

      const slices = computeSlices(fullW, fullH);
      const langCfg = LANG_MAP[state.langKey] || LANG_MAP.auto;
      const renderedCenters = [];
      let totalRendered = 0;
      let failedSlices = 0;

      function appendBubblesToDOM(newBubbles) {
        positionLayer(img, rec);
        const frag = document.createDocumentFragment();
        for (const b of newBubbles) {
          if (!b.translatedText) continue;
          // Khử trùng lặp ở mép cắt giữa 2 lát liền kề
          const isDup = renderedCenters.some(
            ( prev ) =>
              Math.abs(prev.cx - b.normCX) < Math.min(prev.nw, b.normW) * 0.55 &&
              Math.abs(prev.cy - b.normCY) < Math.min(prev.nh, b.normH) * 0.55
          );
          if (isDup) continue;
          renderedCenters.push({ cx: b.normCX, cy: b.normCY, nw: b.normW, nh: b.normH });

          const el = document.createElement("div");
          el.className = "__ct_us_bubble__";
          el.dataset.nw = String(b.normW);
          el.dataset.nh = String(b.normH);
          el.style.left = (b.normCX * 100).toFixed(3) + "%";
          el.style.top = (b.normCY * 100).toFixed(3) + "%";
          el.style.background = b.bg;
          el.style.color = b.fg;

          const span = document.createElement("span");
          span.className = "__ct_us_txt__";
          span.textContent = b.translatedText;
          el.appendChild(span);

          el.addEventListener("click", (ev) => {
            ev.stopPropagation();
            ev.preventDefault();
            el.classList.toggle("ct-peek");
          });
          frag.appendChild(el);
          totalRendered++;
        }
        rec.layerEl.appendChild(frag);
        rec.layerEl.querySelectorAll(".__ct_us_bubble__").forEach(fitBubbleTypography);
      }

      for (let i = 0; i < slices.length; i++) {
        const sl = slices[i];
        const c = document.createElement("canvas");
        c.width = fullW;
        c.height = sl.h;
        const ctx = c.getContext("2d");
        ctx.drawImage(cleanImg, 0, Math.round(sl.y / scale), origW, Math.round(sl.h / scale), 0, 0, fullW, sl.h);

        // Nếu lát cắt chỉ là khoảng trống đen/trắng chuyển cảnh -> bỏ qua ngay trong 0.002s!
        if (!sliceHasHighContrastDetails(ctx, fullW, sl.h)) {
          continue;
        }

        try {
          if (state.groqKey || state.geminiKey) {
            const items = state.groqKey
              ? await processSliceViaGroq(c, langCfg.label)
              : await processSliceViaGemini(c, langCfg.label);

            const sliceBubbles = [];
            for (const it of items) {
              if (!Array.isArray(it.box_2d) || it.box_2d.length < 4 || !it.vi) continue;
              const [ymin, xmin, ymax, xmax] = it.box_2d;
              const x1 = (xmin / 1000) * fullW, y1 = (ymin / 1000) * sl.h;
              const x2 = (xmax / 1000) * fullW, y2 = (ymax / 1000) * sl.h;
              if ((x2 - x1) < 8 || (y2 - y1) < 8) continue;
              const exp = sampleAndExpandBox(ctx, x1, y1, x2, y2, fullW, sl.h);
              sliceBubbles.push({
                normCX: ((exp.minX + exp.maxX) / 2) / fullW,
                normCY: (sl.y + (exp.minY + exp.maxY) / 2) / fullH,
                normW: Math.max(18, exp.maxX - exp.minX) / fullW,
                normH: Math.max(16, exp.maxY - exp.minY) / fullH,
                translatedText: String(it.vi).trim(),
                bg: exp.bg,
                fg: exp.fg
              });
            }
            appendBubblesToDOM(sliceBubbles);
          } else {
            const sliceLines = await ocrSliceViaOCRSpace(c, langCfg.ocr);
            const sliceBubbles = groupSliceLinesToBubbles(
              sliceLines,
              langCfg.vertical,
              sl.y,
              fullW,
              fullH,
              ctx,
              sl.h
            );
            if (sliceBubbles.length > 0) {
              const viArr = await translateBatchGoogleGTX(
                sliceBubbles.map((b) => b.text),
                langCfg.gtx
              );
              sliceBubbles.forEach((b, idx) => {
                b.translatedText = viArr[idx] || b.text;
              });
              appendBubblesToDOM(sliceBubbles);
            }
            // Nhịp nghỉ ngắn khi dùng key chung helloworld để không bị server phạt 429 ở lát tiếp theo
            if (!state.ocrKey && i + 1 < slices.length) {
              await sleep(350);
            }
          }
        } catch (sliceErr) {
          failedSlices++;
          setStatus(sliceErr && sliceErr.message ? sliceErr.message : "Một lát ảnh bị nghẽn mạng");
        }
      }

      if (failedSlices > 0 && totalRendered === 0) {
        throw new Error(
          hasPersonalKey()
            ? "Mạng yếu, đang chờ thử lại"
            : "Key dùng chung đang kẹt 10 lượt/phút — mở 🚀 Tăng tốc dán Key miễn phí để chạy vèo vèo!"
        );
      }

      return totalRendered;
    }

    // --- Co chữ nhị phân vừa khít khung & không bao giờ mất chữ ---
    function fitBubbleTypography(bubbleEl) {
      const span = bubbleEl.querySelector(".__ct_us_txt__");
      if (!span) return;
      const layer = bubbleEl.parentElement;
      if (!layer) return;
      const layerW = layer.clientWidth || 1;
      const layerH = layer.clientHeight || 1;

      const normW = Number(bubbleEl.dataset.nw) || 0.1;
      const normH = Number(bubbleEl.dataset.nh) || 0.05;
      const targetW = Math.max(26, normW * layerW);
      const targetH = Math.max(18, normH * layerH);

      const fontInfo = FONT_MAP[state.fontKey] || FONT_MAP.comic_hand;
      bubbleEl.style.fontFamily = fontInfo.css;
      bubbleEl.style.fontWeight = state.boldText ? "700" : "500";

      bubbleEl.style.width = targetW.toFixed(1) + "px";
      bubbleEl.style.minHeight = targetH.toFixed(1) + "px";
      bubbleEl.style.height = targetH.toFixed(1) + "px";

      const availW = Math.max(16, targetW - 6);
      const availH = Math.max(12, targetH - 4);
      const minPx = Math.max(6.5, 7.5 * Math.min(1.0, state.fontScale));
      const maxPx = Math.max(minPx + 1, state.maxFontPx * state.fontScale);

      let lo = minPx, hi = maxPx, best = minPx;
      for (let step = 0; step < 8; step++) {
        const mid = (lo + hi) / 2;
        span.style.fontSize = mid.toFixed(2) + "px";
        if (span.scrollWidth <= availW + 1 && span.offsetHeight <= availH + 1) {
          best = mid; lo = mid;
        } else {
          hi = mid;
        }
      }
      span.style.fontSize = best.toFixed(2) + "px";

      if (span.offsetHeight > availH + 2 || span.scrollWidth > availW + 2) {
        const widenedW = Math.min(layerW * 0.92, Math.max(targetW, Math.min(targetW * 1.45, targetW + 44)));
        bubbleEl.style.width = widenedW.toFixed(1) + "px";
        bubbleEl.style.height = "auto";
      }
    }

    function applyTypographyToAllBubbles() {
      state.tracked.forEach((rec, img) => {
        if (rec.layerEl) {
          positionLayer(img, rec);
          rec.layerEl.querySelectorAll(".__ct_us_bubble__").forEach(fitBubbleTypography);
        }
      });
    }

    function isComicChapterImg(img, strictForAuto) {
      if (!img || img.tagName !== "IMG") return false;
      if (img.classList.contains("__ct_ad_hidden__")) return false;
      if (img.closest("#__ct_us_fab__, .__ct_ad_hidden__, nav, header, footer")) return false;
      const src = (img.currentSrc || img.src || "").toLowerCase();
      if (!src || src.endsWith(".svg") || src.includes("logo") || src.includes("avatar")) return false;

      const parentA = img.closest("a[href]");
      if (parentA) {
        const href = parentA.getAttribute("href") || parentA.href || "";
        if (matchesAdUrl(href)) return false;
        try { if (!sameSite(new URL(href, location.href).hostname, location.hostname)) return false; } catch (e) {}
      }

      const r = img.getBoundingClientRect();
      const nw = img.naturalWidth || 0, nh = img.naturalHeight || 0;
      if (r.width > r.height * 2.1 && r.height < 260) return false;

      if (strictForAuto) {
        const minAutoW = Math.min(250, window.innerWidth * 0.46);
        if (r.width >= minAutoW && r.height >= 210) return true;
        if (nw >= 480 && nh >= 480 && r.width >= minAutoW) return true;
        return false;
      }
      return (r.width >= 180 && r.height >= 180) || (nw >= 380 && nh >= 380 && r.width >= 150);
    }

    function positionLayer(img, rec) {
      if (!rec || !rec.layerEl) return;
      if (!document.contains(img) || img.classList.contains("__ct_ad_hidden__")) {
        rec.layerEl.style.display = "none";
        return;
      }
      const r = img.getBoundingClientRect();
      if (r.width < 40 || r.height < 40) {
        rec.layerEl.style.display = "none";
        return;
      }
      rec.layerEl.style.display = "block";
      rec.layerEl.style.left = (r.left + window.scrollX) + "px";
      rec.layerEl.style.top = (r.top + window.scrollY) + "px";
      rec.layerEl.style.width = r.width + "px";
      rec.layerEl.style.height = r.height + "px";
    }

    function scheduleSyncPositions() {
      if (state.syncScheduled) return;
      state.syncScheduled = true;
      requestAnimationFrame(() => {
        state.syncScheduled = false;
        applyTypographyToAllBubbles();
      });
    }

    const resizeObs = new ResizeObserver(() => scheduleSyncPositions());

    function enqueueImg(img, force, strictForAuto) {
      if (!img || !img.complete || !(img.naturalWidth > 120)) return;
      if (!isComicChapterImg(img, strictForAuto)) return;
      const currentKey = img.currentSrc || img.src || "";
      if (!currentKey) return;

      let rec = state.tracked.get(img);
      if (!rec) {
        const layer = document.createElement("div");
        layer.className = "__ct_us_layer__" + (state.overlaysVisible ? "" : " ct-hide");
        state.rootLayer.appendChild(layer);
        rec = { key: currentKey, status: "idle", layerEl: layer, autoRetries: 0 };
        state.tracked.set(img, rec);
        resizeObs.observe(img);
      } else if (rec.key !== currentKey) {
        rec.key = currentKey;
        rec.status = "idle";
        rec.autoRetries = 0;
        rec.layerEl.innerHTML = "";
      }

      if (!force && (rec.status === "queued" || rec.status === "working" || rec.status === "done")) return;

      rec.status = "queued";
      positionLayer(img, rec);
      if (!rec.layerEl.querySelector(".__ct_us_bubble__")) {
        rec.layerEl.innerHTML = `<div class="__ct_us_badge__">Chờ dịch...</div>`;
      }
      if (!state.queue.includes(img)) state.queue.push(img);
      updatePillBadge();
      pump();
    }

    async function pump() {
      updatePillBadge();
      const limit = getMaxInflight();
      if (state.inflight >= limit || !state.queue.length) return;

      state.queue.sort((a, b) => {
        const ra = a.getBoundingClientRect();
        const rb = b.getBoundingClientRect();
        const scoreA = ra.bottom < 0 ? Math.abs(ra.bottom) + 5000 : Math.abs(ra.top - 80);
        const scoreB = rb.bottom < 0 ? Math.abs(rb.bottom) + 5000 : Math.abs(rb.top - 80);
        return scoreA - scoreB;
      });

      while (state.inflight < getMaxInflight() && state.queue.length > 0) {
        const img = state.queue.shift();
        const rec = state.tracked.get(img);
        if (!rec || !document.contains(img)) continue;

        state.inflight++;
        rec.status = "working";
        positionLayer(img, rec);
        rec.layerEl.innerHTML = `<div class="__ct_us_badge__">Đang dịch...</div>`;
        updatePillBadge();

        (async () => {
          try {
            const badge = rec.layerEl.querySelector(".__ct_us_badge__");
            const count = await streamTranslateComicImage(img, rec);
            if (badge && badge.parentNode) badge.remove();
            rec.status = "done";
            rec.autoRetries = 0;
            setStatus(`Đã dịch xong (${count} ô thoại) — cuộn tiếp tự dịch!`);
          } catch (err) {
            const msg = err && err.message ? err.message : "Nghẽn mạng";
            // Tự động xếp hàng dịch lại ngầm tối đa 2 lần nữa mà KHÔNG bắt người dùng bấm tay!
            if ((rec.autoRetries || 0) < 2) {
              rec.autoRetries = (rec.autoRetries || 0) + 1;
              rec.status = "idle";
              rec.layerEl.innerHTML = `<div class="__ct_us_badge__">Đang tự thử lại (${rec.autoRetries}/2)...</div>`;
              setTimeout(() => enqueueImg(img, true, false), 3500 * rec.autoRetries);
            } else {
              rec.status = "error";
              rec.layerEl.innerHTML = `<div class="__ct_us_badge__" style="background:#b91c1c !important">Quá tải Key chung (Chạm thử lại)</div>`;
              rec.layerEl.firstChild.onclick = (ev) => {
                ev.stopPropagation();
                rec.autoRetries = 0;
                enqueueImg(img, true, false);
              };
            }
            setStatus(msg);
          } finally {
            state.inflight = Math.max(0, state.inflight - 1);
            updatePillBadge();
            pump();
          }
        })();
      }
    }

    const lookaheadIO = new IntersectionObserver((entries) => {
      if (!state.autoScroll) return;
      for (const entry of entries) {
        if (entry.isIntersecting) {
          const img = entry.target;
          if (img.complete && img.naturalWidth > 120) enqueueImg(img, false, true);
        }
      }
    }, {
      root: null,
      // Với key chung chỉ đón đầu vừa phải 1200px để dồn quota cho đúng ảnh đang đọc; có key riêng đón đầu 2800px!
      rootMargin: hasPersonalKey() ? "900px 0px 2800px 0px" : "400px 0px 1200px 0px",
      threshold: 0.01
    });

    function watchImgElement(img) {
      if (!img || img.tagName !== "IMG") return;
      if (!img.__ctObservedV5) {
        img.__ctObservedV5 = true;
        lookaheadIO.observe(img);
        img.addEventListener("load", () => {
          if (state.adBlock) sweepVisualAds();
          scheduleSyncPositions();
          if (state.autoScroll) {
            const ahead = hasPersonalKey() ? 2800 : 1200;
            const r = img.getBoundingClientRect();
            if (r.bottom >= -400 && r.top <= window.innerHeight + ahead) {
              enqueueImg(img, false, true);
            }
          }
        });
      }
      if (state.autoScroll && img.complete && img.naturalWidth > 120) {
        const ahead = hasPersonalKey() ? 2800 : 1200;
        const r = img.getBoundingClientRect();
        if (r.bottom >= -400 && r.top <= window.innerHeight + ahead) {
          enqueueImg(img, false, true);
        }
      }
    }

    function scanAndEnqueueLookahead() {
      if (state.adBlock) sweepVisualAds();
      document.querySelectorAll("img").forEach(watchImgElement);
    }

    function translateEntirePageNow() {
      if (state.adBlock) sweepVisualAds();
      const imgs = Array.from(document.querySelectorAll("img"));
      let count = 0;
      for (const img of imgs) {
        if (img.classList.contains("__ct_ad_hidden__")) continue;
        const lazySrc =
          img.getAttribute("data-src") ||
          img.getAttribute("data-original") ||
          img.getAttribute("data-lazy-src") ||
          img.getAttribute("data-url");
        if (lazySrc && (!img.src || img.src.includes("1x1") || img.src.includes("blank") || img.naturalWidth <= 10)) {
          try { img.src = new URL(lazySrc, location.href).href; } catch (e) { img.src = lazySrc; }
        }
        img.loading = "eager";
        watchImgElement(img);
        if (img.complete && img.naturalWidth > 120 && isComicChapterImg(img, false)) {
          enqueueImg(img, false, false);
          count++;
        } else {
          img.addEventListener("load", () => enqueueImg(img, false, false), { once: true });
        }
      }
      setStatus(`Đã xếp hàng dịch cả chương (${count} ảnh)...`);
    }

    function retranslateAll() {
      state.queue = [];
      state.tracked.forEach((rec) => {
        rec.status = "idle";
        rec.autoRetries = 0;
        if (rec.layerEl) rec.layerEl.innerHTML = "";
      });
      scanAndEnqueueLookahead();
    }

    const domMO = new MutationObserver((mutations) => {
      let needAdSweep = false;
      for (const m of mutations) {
        if (m.type === "childList") {
          m.addedNodes.forEach((n) => {
            if (n.nodeType === 1) {
              needAdSweep = true;
              if (n.tagName === "IMG") watchImgElement(n);
              else if (n.querySelectorAll) n.querySelectorAll("img").forEach(watchImgElement);
            }
          });
        } else if (m.type === "attributes" && m.target && m.target.tagName === "IMG") {
          watchImgElement(m.target);
        }
      }
      if (needAdSweep && state.adBlock) sweepVisualAds();
    });

    domMO.observe(document.documentElement, {
      childList: true,
      subtree: true,
      attributes: true,
      attributeFilter: ["src", "srcset", "data-src", "data-original", "class"]
    });

    window.addEventListener("scroll", () => {
      scheduleSyncPositions();
      if (state.autoScroll) scanAndEnqueueLookahead();
    }, { passive: true });

    window.addEventListener("resize", scheduleSyncPositions, { passive: true });

    sweepVisualAds();
    scanAndEnqueueLookahead();
    setInterval(() => {
      if (state.adBlock) sweepVisualAds();
      if (state.autoScroll) scanAndEnqueueLookahead();
    }, 1600);
  }
})();
