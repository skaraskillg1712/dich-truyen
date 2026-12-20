import Foundation

enum ComicScannerScript {

    /// Chạy ngay từ .atDocumentStart (trước mọi script quảng cáo của trang web) để khóa chết popup, tab-under và chuyển hướng lén
    static let earlyShieldSource: String = #"""
    (function() {
      if (window.__CT_EARLY_SHIELD__) return;
      window.__CT_EARLY_SHIELD__ = true;

      function isAdBlockOn() {
        return !document.documentElement || document.documentElement.getAttribute("data-ct-adblock") !== "0";
      }

      function pingAdBlocked() {
        try {
          if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.comicTrans) {
            window.webkit.messageHandlers.comicTrans.postMessage({ type: "adBlocked" });
          }
        } catch (e) {}
      }

      let lastTouchTs = 0;
      const realSetTimeout = window.setTimeout.bind(window);

      // 1. Khóa cứng window.open
      const fakeWin = {
        closed: false, opener: null,
        focus: function() {}, blur: function() {}, close: function() {}, postMessage: function() {},
        document: { write: function() {}, open: function() {}, close: function() {} },
        location: { href: "about:blank", assign: function() {}, replace: function() {} }
      };
      try {
        Object.defineProperty(window, "open", {
          configurable: false,
          writable: false,
          value: function() {
            pingAdBlocked();
            return fakeWin;
          }
        });
      } catch (e) {}

      // 2. Khóa thuộc tính target="_blank" trên thẻ <a>
      try {
        Object.defineProperty(HTMLAnchorElement.prototype, "target", {
          configurable: true,
          get: function() { return isAdBlockOn() ? "" : (this.getAttribute("target") || ""); },
          set: function(v) {
            if (isAdBlockOn()) { this.removeAttribute("target"); return; }
            this.setAttribute("target", v);
          }
        });
      } catch (e) {}

      // 3. Hủy setTimeout lén đổi location.href ngay sau khi chạm màn hình
      try {
        window.setTimeout = function(fn, delay) {
          if (isAdBlockOn() && typeof fn === "function") {
            try {
              const code = Function.prototype.toString.call(fn).toLowerCase();
              if (
                code.includes("popunder") || code.includes("tabunder") ||
                (Date.now() - lastTouchTs < 1800 && (Number(delay) || 0) < 2500 &&
                 (code.includes("location.href") || code.includes("location.replace") || code.includes("location.assign")))
              ) {
                pingAdBlocked();
                return 0;
              }
            } catch (e) {}
          }
          return realSetTimeout.apply(window, arguments);
        };
      } catch (e) {}

      // 4. Chặn bẫy lớp phủ trong suốt đè toàn màn hình (clickjacking)
      function isInvisibleOverlay(el) {
        if (!el || !el.getBoundingClientRect) return false;
        if (el.closest && el.closest("#__ct_root_layer__, #__ct_zap_banner__")) return false;
        const sig = ((el.id || "") + " " + (el.className || "")).toLowerCase();
        if (sig.includes("cloudflare") || sig.includes("turnstile") || sig.includes("captcha")) return false;
        const r = el.getBoundingClientRect();
        if (r.width < window.innerWidth * 0.55 || r.height < window.innerHeight * 0.35) return false;
        const st = window.getComputedStyle(el);
        if (st.position !== "fixed" && st.position !== "absolute") return false;
        const op = parseFloat(st.opacity);
        const bg = st.backgroundColor || "";
        const transparent = op < 0.12 || bg === "transparent" || bg === "rgba(0, 0, 0, 0)";
        if (transparent && !(el.querySelector && el.querySelector("img"))) return true;
        return false;
      }

      ["touchstart", "pointerdown", "mousedown", "click"].forEach(function(evt) {
        window.addEventListener(evt, function(ev) {
          if (!isAdBlockOn()) return;
          lastTouchTs = Date.now();
          const t = ev.target;
          if (!t) return;
          if (isInvisibleOverlay(t)) {
            ev.preventDefault();
            ev.stopImmediatePropagation();
            try { t.remove(); } catch (e) {}
            pingAdBlocked();
            return;
          }
          const a = t.closest ? t.closest("a") : null;
          if (a) {
            if (isInvisibleOverlay(a)) {
              ev.preventDefault();
              ev.stopImmediatePropagation();
              try { a.remove(); } catch (e) {}
              pingAdBlocked();
              return;
            }
            a.removeAttribute("target");
          } else if (evt === "click") {
            if (t === document.body || t === document.documentElement) {
              ev.stopImmediatePropagation();
            }
          }
        }, { capture: true, passive: false });
      });
    })();
    """#

    /// Bộ quét ảnh truyện, xóa hộp quảng cáo đè trang và vẽ khung thoại Tiếng Việt chống chồng lấp 100%
    static let source: String = #"""
    (function() {
      if (window.__ComicTrans) return;
      if (window !== window.top && ((window.innerWidth || 0) < 250 || (window.innerHeight || 0) < 200)) return;

      const hostZapKey = "__ct_zap_" + (location.hostname || "default");
      function loadZapped() {
        try { return JSON.parse(localStorage.getItem(hostZapKey) || "[]") || []; } catch (e) { return []; }
      }
      function saveZapped(arr) {
        try { localStorage.setItem(hostZapKey, JSON.stringify(arr)); } catch (e) {}
      }

      const state = {
        autoTranslate: true,
        webTranslate: true,
        tabActive: true,
        overlaysVisible: true,
        adBlock: true,
        zapMode: false,
        zappedTokens: loadZapped(),
        fontScale: 0.95,
        maxFontPx: 15.0,
        fontFamily: "'Chalkboard SE', 'Arial Rounded MT Bold', -apple-system, sans-serif",
        maxInflight: 2,
        inflightCount: 0,
        reqSeq: 0,
        queue: [],
        tracked: new Map(),
        byImageId: new Map(),
        rootLayer: null,
        zapBanner: null,
        syncScheduled: false,
        autoPilotTimer: null,
        autoPilotActive: false,
        lastAutoTickTs: 0,
        autoPilotBottomTicks: 0,
        autoPilotLastCheckY: -1,
        autoPilotSameYStallTicks: 0,
        maxAutoPilotScrollY: 0,
        maxAutoPilotPercent: 0,
        manualFinishNotifiedForUrl: "",
        scrollSaveTimer: null,
        userTouchedSinceLoad: false,
        restoringUntilTs: 0,
        restoreTargetY: 0,
        webTextBatchSeq: 0,
        webTextInflight: 0,
        webTextCache: new Map(),
        webPendingBatches: new Map(),
        webTextTrackedNodes: new Set(),
        webScanTimer: null,
        origDocTitle: "",
        lastAppliedDocTitleVi: "",
        corsBlockedHosts: new Set()
      };

      const AD_SNIPPETS = [
        "doubleclick.", "googlesyndication.", "popads.", "popcash.", "exoclick.",
        "juicyads.", "propellerads.", "adsterra.", "hilltopads.", "tsyndicate.",
        "onclick", "magsrv.", "realsrv.", "bet88", "8xbet", "okvip", "f8bet",
        "jun88", "new88", "hi88", "mb66", "789bet", "kubet", "shbet", "go88",
        "sunwin", "rikvip", "fb88", "w88", "188bet", "fun88", "bk8", "ae888",
        "s666", "ee88", "qh88", "mu88", "tk88", "vn88", "1xbet", "shopee.",
        "shope.ee", "lazada.", "vt.tiktok.com", "itunes.apple.com", "apps.apple.com",
        "bit.ly/", "t.me/"
      ];

      function getViewportHeight() {
        const ih = window.innerHeight || 0;
        const ch = (document.documentElement && document.documentElement.clientHeight) || 0;
        if (ih > 80 && ch > 80) return Math.min(ih, ch);
        if (ih > 80) return ih;
        if (ch > 80) return ch;
        return 620;
      }

      function getViewportWidth() {
        const iw = window.innerWidth || 0;
        const cw = (document.documentElement && document.documentElement.clientWidth) || 0;
        if (iw > 80 && cw > 80) return Math.min(iw, cw);
        if (iw > 80) return iw;
        if (cw > 80) return cw;
        return 390;
      }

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

      function isSafeChallenge(el) {
        if (!el) return false;
        const sig = ((el.id || "") + " " + (el.className || "") + " " + (el.src || "")).toLowerCase();
        return sig.includes("cloudflare") || sig.includes("turnstile") || sig.includes("recaptcha") || sig.includes("hcaptcha") || sig.includes("disqus");
      }

      function isAdURL(raw) {
        if (!raw) return false;
        const s = String(raw).toLowerCase();
        for (const k of AD_SNIPPETS) {
          if (s.includes(k)) return true;
        }
        return /\/(ads?|banner|popunder|tabunder|aff|sponsor)(\/|\?|_|-|$)/.test(s);
      }

      function hideAdNode(el) {
        if (!el || el.classList.contains("__ct_ad_hidden__") || isSafeChallenge(el)) return;
        if (el.id === "__ct_root_layer__" || el.id === "__ct_zap_banner__") return;
        if (el.closest && el.closest("#__ct_root_layer__, #__ct_zap_banner__")) return;
        el.classList.add("__ct_ad_hidden__");
        if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.comicTrans) {
          window.webkit.messageHandlers.comicTrans.postMessage({ type: "adBlocked" });
        }
      }

      function sweepVisualAds() {
        if (!state.adBlock || !document.body) return;
        try {
          for (const token of state.zappedTokens) {
            if (!token) continue;
            if (token.startsWith("img:")) {
              const needle = token.slice(4);
              document.querySelectorAll("img").forEach((im) => {
                if ((im.currentSrc || im.src || "").includes(needle)) hideAdNode(im.closest("a") || im);
              });
            } else {
              try { document.querySelectorAll(token).forEach(hideAdNode); } catch (e) {}
            }
          }

          document.querySelectorAll("a[target='_blank'], base[target]").forEach((el) => el.removeAttribute("target"));

          // 1. Ẩn iframe bên thứ 3 & khung Google Ads
          document.querySelectorAll("iframe, ins.adsbygoogle, [id^='div-gpt-ad']").forEach((ifr) => {
            if (ifr.classList.contains("__ct_ad_hidden__") || isSafeChallenge(ifr)) return;
            if (ifr.tagName !== "IFRAME") { hideAdNode(ifr); return; }
            const src = ifr.getAttribute("src") || ifr.src || "";
            if (!src || src === "about:blank" || isAdURL(src)) { hideAdNode(ifr); return; }
            try {
              if (!sameSite(new URL(src, location.href).hostname, location.hostname)) hideAdNode(ifr);
            } catch (e) {}
          });

          // 2. Ẩn thẻ <a> trỏ ra web ngoài mà bọc ảnh/video quảng cáo
          document.querySelectorAll("a[href]").forEach((a) => {
            if (a.classList.contains("__ct_ad_hidden__")) return;
            const h = a.getAttribute("href") || a.href || "";
            if (!h || h.startsWith("#") || h.startsWith("javascript:")) return;
            let ext = false;
            try { ext = !sameSite(new URL(h, location.href).hostname, location.hostname); } catch (e) {}
            if ((ext || isAdURL(h)) && a.querySelector("img, video, picture, canvas, iframe")) {
              hideAdNode(a);
            }
          });

          // 3. Ẩn dải banner .GIF nhấp nháy & video quảng cáo tự chạy
          document.querySelectorAll("img").forEach((im) => {
            if (im.classList.contains("__ct_ad_hidden__")) return;
            const s = (im.currentSrc || im.src || "").toLowerCase();
            const r = im.getBoundingClientRect();
            const w = r.width || im.naturalWidth || 0;
            const h = r.height || im.naturalHeight || 0;
            if (isAdURL(s) || ((s.includes(".gif") || s.startsWith("data:image/gif")) && w >= 200 && h >= 25 && h <= 265 && w >= h * 1.9)) {
              hideAdNode(im.closest("a") || im);
            }
          });

          document.querySelectorAll("video").forEach((v) => {
            if (!v.classList.contains("__ct_ad_hidden__") && (v.autoplay || v.loop || v.muted) && v.getBoundingClientRect().height < 320) {
              hideAdNode(v.closest("a") || v);
            }
          });

          // 4. Ẩn hộp Popup Modal đè giữa màn hình & thanh quảng cáo ghim đáy/đỉnh (position: fixed / sticky)
          document.querySelectorAll("div, aside, section").forEach((el) => {
            if (el.classList.contains("__ct_ad_hidden__") || isSafeChallenge(el)) return;
            if (el.id === "__ct_root_layer__" || el.id === "__ct_zap_banner__") return;
            if (el.closest && el.closest("#__ct_root_layer__, #__ct_zap_banner__, nav, header")) return;
            const st = window.getComputedStyle(el);
            if (st.position !== "fixed" && st.position !== "sticky") return;

            // Bảo vệ khung chứa nhiều ảnh truyện thật
            const tallImgs = Array.from(el.querySelectorAll("img")).filter((i) => i.getBoundingClientRect().height > 320);
            if (tallImgs.length >= 2) return;

            const r = el.getBoundingClientRect();
            const z = parseInt(st.zIndex, 10) || 0;
            const hasAdContent = Array.from(el.querySelectorAll("a[href], img, video, iframe")).some((node) => {
              if (node.tagName === "IFRAME" || node.tagName === "VIDEO") return true;
              if (node.tagName === "IMG") {
                const s = (node.currentSrc || node.src || "").toLowerCase();
                return s.includes(".gif") || isAdURL(s);
              }
              if (node.tagName === "A") {
                const h = node.getAttribute("href") || node.href || "";
                if (isAdURL(h)) return true;
                try { return !sameSite(new URL(h, location.href).hostname, location.hostname); } catch (e) { return false; }
              }
              return false;
            });

            if (hasAdContent && (r.height < 380 || z >= 50)) {
              hideAdNode(el);
              if (document.body && window.getComputedStyle(document.body).overflow === "hidden") {
                document.body.style.setProperty("overflow", "auto", "important");
              }
              if (document.documentElement && window.getComputedStyle(document.documentElement).overflow === "hidden") {
                document.documentElement.style.setProperty("overflow", "auto", "important");
              }
            }
          });
        } catch (e) {}
      }

      function ensureStylesAndRoot() {
        if (!document.getElementById("__ct_style__")) {
          const st = document.createElement("style");
          st.id = "__ct_style__";
          st.textContent = `
            html.__ct_adblock_on__ .__ct_ad_hidden__ {
              display: none !important;
              visibility: hidden !important;
              max-height: 0 !important;
              overflow: hidden !important;
              pointer-events: none !important;
            }
            #__ct_zap_banner__ {
              position: fixed !important;
              top: 10px !important;
              left: 50% !important;
              transform: translateX(-50%) !important;
              background: #dc2626 !important;
              color: #fff !important;
              font: 700 12.5px/1.3 -apple-system, sans-serif !important;
              padding: 8px 15px !important;
              border-radius: 999px !important;
              box-shadow: 0 4px 16px rgba(0,0,0,0.35) !important;
              z-index: 2147483647 !important;
              display: none;
            }
            #__ct_zap_banner__.show { display: block !important; }
            #__ct_root_layer__,
            #__ct_root_layer__ * {
              pointer-events: none !important;
            }
            #__ct_root_layer__ {
              position: absolute !important;
              top: 0 !important;
              left: 0 !important;
              width: 0 !important;
              height: 0 !important;
              overflow: visible !important;
              pointer-events: none !important;
              z-index: 2147483600 !important;
            }
            .__ct_img_layer__ {
              position: absolute !important;
              pointer-events: none !important;
              overflow: hidden !important;
              transition: opacity 0.14s ease !important;
            }
            .__ct_img_layer__.ct-hidden {
              opacity: 0 !important;
              pointer-events: none !important;
            }
            /* KHÓA CHẶT KHUNG Ô THOẠI + XUYÊN CẢM ỨNG 100%: Bấm vào nút/link nằm dưới ô dịch ăn ngay lập tức! */
            .__ct_bubble__ {
              position: absolute !important;
              box-sizing: border-box !important;
              display: flex !important;
              align-items: center !important;
              justify-content: center !important;
              text-align: center !important;
              font-weight: 700 !important;
              line-height: 1.10 !important;
              padding: 1px 2.5px !important;
              border-radius: 5px !important;
              box-shadow: 0 0.5px 2px rgba(0,0,0,0.14) !important;
              pointer-events: none !important;
              user-select: none !important;
              -webkit-user-select: none !important;
              overflow: hidden !important;
              word-break: break-word !important;
              overflow-wrap: anywhere !important;
              transition: opacity 0.15s ease !important;
            }
            .__ct_bubble__.ct-peek {
              opacity: 0.06 !important;
            }
            .__ct_bubble_txt__ {
              display: block !important;
              width: 100% !important;
              text-align: center !important;
              line-height: 1.10 !important;
              pointer-events: none !important;
              word-break: break-word !important;
              overflow-wrap: anywhere !important;
            }
            .__ct_spinner_badge__ {
              position: absolute !important;
              top: 8px !important;
              right: 8px !important;
              background: rgba(18, 24, 42, 0.82) !important;
              color: #fff !important;
              font-family: -apple-system, sans-serif !important;
              font-size: 11px !important;
              font-weight: 600 !important;
              padding: 3px 8px !important;
              border-radius: 999px !important;
              pointer-events: none !important;
            }
          `;
          (document.head || document.documentElement).appendChild(st);
        }

        document.documentElement.classList.toggle("__ct_adblock_on__", state.adBlock);
        document.documentElement.setAttribute("data-ct-adblock", state.adBlock ? "1" : "0");

        if (!state.zapBanner || !document.documentElement.contains(state.zapBanner)) {
          const zb = document.createElement("div");
          zb.id = "__ct_zap_banner__";
          zb.textContent = "🎯 Chạm vào banner quảng cáo để ẩn vĩnh viễn (Chạm vào đây để thoát)";
          zb.addEventListener("click", (e) => {
            e.stopPropagation();
            state.zapMode = false;
            zb.classList.remove("show");
            if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.comicTrans) {
              window.webkit.messageHandlers.comicTrans.postMessage({ type: "zapExited" });
            }
          });
          document.documentElement.appendChild(zb);
          state.zapBanner = zb;
        }
        state.zapBanner.classList.toggle("show", state.zapMode);

        if (!state.rootLayer || !document.documentElement.contains(state.rootLayer)) {
          const root = document.createElement("div");
          root.id = "__ct_root_layer__";
          document.documentElement.appendChild(root);
          state.rootLayer = root;
        }
      }

      // Chế độ chạm tay ẩn quảng cáo thủ công
      window.addEventListener("click", (ev) => {
        if (!state.zapMode) return;
        if (ev.target && ev.target.closest && ev.target.closest("#__ct_zap_banner__")) return;
        ev.preventDefault();
        ev.stopImmediatePropagation();
        const target = ev.target;
        const container = (target.closest && target.closest("a, iframe")) || target;
        hideAdNode(container);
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
          saveZapped(state.zappedTokens);
        }
      }, true);

      function isPlaceholderURL(raw) {
        if (!raw) return true;
        const s = String(raw).toLowerCase();
        return (
          s.startsWith("about:") ||
          s.includes("1x1") ||
          s.includes("blank.") ||
          s.includes("spacer.") ||
          s.includes("empty.gif") ||
          /\/(loading|lazyload|placeholder|spinner|preload)([-_.]|\b)/.test(s)
        );
      }

      function extractCssBgURL(el) {
        if (!el || el.tagName === "IMG" || el.tagName === "CANVAS") return "";
        const dataBg = el.getAttribute && (el.getAttribute("data-bg") || el.getAttribute("data-background"));
        if (dataBg && !isPlaceholderURL(dataBg)) {
          try { return new URL(dataBg.trim(), location.href).href; } catch (e) { return dataBg.trim(); }
        }
        let bg = (el.style && el.style.backgroundImage) || "";
        if (!bg || bg === "none") {
          const r = el.getBoundingClientRect();
          if (r.width < 200 || r.height < 180 || el.children.length > 3) return "";
          if (el.querySelector && el.querySelector("img, canvas")) return "";
          try { bg = window.getComputedStyle(el).backgroundImage || ""; } catch (e) { bg = ""; }
        }
        if (!bg || bg === "none" || !bg.includes("url(")) return "";
        const m = bg.match(/url\(["']?([^"')]+)["']?\)/i);
        if (!m || !m[1] || isPlaceholderURL(m[1])) return "";
        try { return new URL(m[1].trim(), location.href).href; } catch (e) { return m[1].trim(); }
      }

      function isCanvasPainted(canvas) {
        if (!canvas || canvas.tagName !== "CANVAS") return false;
        const cw = canvas.width || 0;
        const ch = canvas.height || 0;
        if (cw < 180 || ch < 100) return false;
        try {
          const ctx = canvas.getContext("2d", { willReadFrequently: true }) || canvas.getContext("2d");
          if (!ctx) {
            // Canvas dùng WebGL để dựng trang truyện -> coi là đã vẽ
            canvas.__ctSolidBlank = false;
            return true;
          }
          let firstSig = null;
          let nonTransparentCount = 0;
          const pts = [
            [0.2, 0.15], [0.5, 0.15], [0.8, 0.15],
            [0.25, 0.38], [0.5, 0.40], [0.75, 0.42],
            [0.25, 0.62], [0.5, 0.64], [0.75, 0.66],
            [0.2, 0.85], [0.5, 0.85], [0.8, 0.85]
          ];
          for (const [fx, fy] of pts) {
            const px = Math.min(cw - 1, Math.max(0, Math.floor(cw * fx)));
            const py = Math.min(ch - 1, Math.max(0, Math.floor(ch * fy)));
            const d = ctx.getImageData(px, py, 1, 1).data;
            if (d[3] > 20) nonTransparentCount++;
            const sig = (d[0] >> 3) + "_" + (d[1] >> 3) + "_" + (d[2] >> 3) + "_" + (d[3] >> 4);
            if (firstSig === null) {
              firstSig = sig;
            } else if (sig !== firstSig && nonTransparentCount >= 1) {
              canvas.__ctSolidBlank = false;
              return true;
            }
          }
          // Nếu 100% điểm kiểm tra đều đã tô màu đục đồng nhất (khúc tranh khoảng trắng / nền đen chuyển cảnh không có chữ!) ->
          // coi là ĐÃ VẼ XONG và đánh dấu trống để bỏ qua ngay trong 0ms (không bị kẹt 8 giây chờ vẽ)!
          if (nonTransparentCount >= pts.length) {
            canvas.__ctSolidBlank = true;
            return true;
          }
          return false;
        } catch (e) {
          // Lỗi CORS SecurityError khi getImageData chứng tỏ trang web ĐÃ vẽ ảnh truyện từ CDN lên canvas!
          canvas.__ctSolidBlank = false;
          return true;
        }
      }

      function resolveImageURL(el) {
        if (!el) return "";
        if (el.tagName === "CANVAS") {
          if (!el.__ctCanvasUid) {
            el.__ctCanvasUid = "cv_" + (++state.reqSeq);
          }
          return "canvas://" + (location.host || "local") + location.pathname + "#" + el.__ctCanvasUid + "_" + (el.width || 0) + "x" + (el.height || 0);
        }
        if (el.tagName !== "IMG") {
          return extractCssBgURL(el);
        }
        const candidates = [
          el.currentSrc, el.src,
          el.getAttribute("data-src"), el.getAttribute("data-original"),
          el.getAttribute("data-lazy-src"), el.getAttribute("data-lazy"),
          el.getAttribute("data-echo"), el.getAttribute("data-url")
        ];
        for (const raw of candidates) {
          if (raw && typeof raw === "string") {
            const t = raw.trim();
            if (t && !isPlaceholderURL(t)) {
              try { return new URL(t, location.href).href; } catch (e) { return t; }
            }
          }
        }
        return "";
      }

      function isElementReady(el) {
        if (!el) return false;
        if (el.tagName === "IMG") {
          const cur = el.currentSrc || el.src || "";
          return el.complete && (el.naturalWidth || 0) > 120 && !isPlaceholderURL(cur);
        }
        if (el.tagName === "CANVAS") {
          return isCanvasPainted(el);
        }
        return !!extractCssBgURL(el);
      }

      function getElementNaturalSize(el) {
        if (!el) return { nw: 0, nh: 0 };
        if (el.tagName === "IMG") return { nw: el.naturalWidth || 0, nh: el.naturalHeight || 0 };
        if (el.tagName === "CANVAS") return { nw: el.width || 0, nh: el.height || 0 };
        return { nw: 0, nh: 0 };
      }

      function queryComicElements() {
        const set = new Set();
        document.querySelectorAll("img, canvas, [style*='background-image'], [data-bg], [data-background]").forEach((el) => {
          set.add(el);
        });
        return Array.from(set);
      }

      function isComicImage(img) {
        if (!img) return false;
        if (img.classList && img.classList.contains("__ct_ad_hidden__")) return false;
        if (img.closest && img.closest("nav, header, footer, .__ct_ad_hidden__")) return false;

        const parentA = img.closest ? img.closest("a[href]") : null;
        if (parentA) {
          const h = parentA.getAttribute("href") || parentA.href || "";
          if (isAdURL(h)) return false;
          try { if (!sameSite(new URL(h, location.href).hostname, location.hostname)) return false; } catch (e) {}
        }

        const rect = img.getBoundingClientRect();

        if (img.tagName === "CANVAS") {
          return rect.width >= 180 && rect.height >= 130 && (img.width || 0) >= 180 && (img.height || 0) >= 100;
        }

        if (img.tagName !== "IMG") {
          const bgUrl = extractCssBgURL(img);
          if (!bgUrl || bgUrl.endsWith(".svg") || isAdURL(bgUrl)) return false;
          return rect.width >= 195 && rect.height >= 180;
        }

        const src = (img.currentSrc || img.src || "").toLowerCase();
        if (!src || src.endsWith(".svg") || src.includes("logo") || src.includes("avatar") || isPlaceholderURL(src)) {
          return false;
        }

        const nw = img.naturalWidth || 0;
        const nh = img.naturalHeight || 0;

        // Chỉ loại trừ ảnh động .gif dẹt ngang (banner quảng cáo), GIỮ LẠI toàn bộ ảnh truyện bị web cắt thành lát mỏng!
        if ((src.includes(".gif") || src.startsWith("data:image/gif")) && rect.width > rect.height * 1.9 && rect.height < 265) {
          return false;
        }
        if (rect.width >= 185 && rect.height >= 42) return true;
        if (nw >= 380 && nh >= 60 && (rect.width >= 120 || rect.width === 0)) return true;
        return false;
      }

      function ensureLayerForRecord(img, rec) {
        ensureStylesAndRoot();
        if (!rec.layerEl) {
          const layer = document.createElement("div");
          layer.className = "__ct_img_layer__" + (state.overlaysVisible ? "" : " ct-hidden");
          layer.dataset.ctReqId = rec.id;
          state.rootLayer.appendChild(layer);
          rec.layerEl = layer;
          resizeObserver.observe(img);
        } else {
          rec.layerEl.dataset.ctReqId = rec.id;
        }
        positionLayer(img, rec);
      }

      function positionLayer(img, rec) {
        if (!rec || !rec.layerEl) return;
        if (!document.contains(img) || img.classList.contains("__ct_ad_hidden__")) {
          rec.layerEl.style.display = "none";
          return;
        }
        const rect = img.getBoundingClientRect();
        if (rect.width < 40 || rect.height < 40) {
          rec.layerEl.style.display = "none";
          return;
        }
        rec.layerEl.style.display = "block";
        rec.layerEl.style.left = (rect.left + window.scrollX) + "px";
        rec.layerEl.style.top = (rect.top + window.scrollY) + "px";
        rec.layerEl.style.width = rect.width + "px";
        rec.layerEl.style.height = rect.height + "px";
      }

      function scheduleSyncAllPositions() {
        if (state.syncScheduled) return;
        state.syncScheduled = true;
        requestAnimationFrame(() => {
          state.syncScheduled = false;
          state.tracked.forEach((rec, img) => {
            if (rec.layerEl) {
              positionLayer(img, rec);
              layoutAndFitBubblesInLayer(rec.layerEl);
            }
          });
        });
      }

      // =========================================================================
      // THUẬT TOÁN CO GIÃN THÔNG MINH VÀO VÙNG TRỐNG AN TOÀN (KHÔNG MẤT CHỮ & KHÔNG ĐÈ NHAU)
      // 1. Giữ khoảng cách an toàn tối thiểu 2px giữa mọi ô thoại.
      // 2. Nếu câu Tiếng Việt dài hơn ô chữ gốc, tự động nới khung ra vùng trống xung quanh
      //    (chỉ nới tối đa tới sát ranh giới ô kế bên, tuyệt đối không đè lên nhau!).
      // 3. Co chữ mượt tới khi 100% chữ nằm trọn trong khung, không bao giờ cắt cụt chữ!
      // =========================================================================
      function layoutAndFitBubblesInLayer(layerEl) {
        const lw = layerEl.clientWidth;
        const lh = layerEl.clientHeight;
        if (lw <= 20 || lh <= 16) return;

        const nodes = Array.from(layerEl.querySelectorAll(".__ct_bubble__"));
        if (!nodes.length) return;

        // 1. Tọa độ khởi tạo từ Swift
        const boxes = nodes.map((el) => {
          const nx = Number(el.dataset.nx) || 0;
          const ny = Number(el.dataset.ny) || 0;
          const nw = Number(el.dataset.nw) || 0.1;
          const nh = Number(el.dataset.nh) || 0.05;
          let x1 = nx * lw;
          let y1 = ny * lh;
          let x2 = (nx + nw) * lw;
          let y2 = (ny + nh) * lh;
          if (x2 - x1 < 26) {
            const mid = (x1 + x2) * 0.5;
            x1 = Math.max(1, mid - 13);
            x2 = Math.min(lw - 1, mid + 13);
          }
          if (y2 - y1 < 18) {
            const mid = (y1 + y2) * 0.5;
            y1 = Math.max(1, mid - 9);
            y2 = Math.min(lh - 1, mid + 9);
          }
          return { el, x1, y1, x2, y2 };
        });

        // 2. Tách biên khởi tạo nếu có 2 ô chạm nhau
        const gap = 2.0;
        function separateAll(arr) {
          for (let pass = 0; pass < 2; pass++) {
            for (let i = 0; i < arr.length; i++) {
              for (let j = i + 1; j < arr.length; j++) {
                const a = arr[i], b = arr[j];
                const ix = Math.min(a.x2, b.x2) - Math.max(a.x1, b.x1);
                const iy = Math.min(a.y2, b.y2) - Math.max(a.y1, b.y1);
                if (ix > -gap && iy > -gap) {
                  const dy = Math.abs((a.y1 + a.y2) * 0.5 - (b.y1 + b.y2) * 0.5);
                  const dx = Math.abs((a.x1 + a.x2) * 0.5 - (b.x1 + b.x2) * 0.5);
                  if (dy >= dx * 0.4) {
                    const midY = (Math.max(a.y1, b.y1) + Math.min(a.y2, b.y2)) * 0.5;
                    if ((a.y1 + a.y2) <= (b.y1 + b.y2)) {
                      a.y2 = Math.max(a.y1 + 12, midY - gap * 0.5);
                      b.y1 = Math.min(b.y2 - 12, midY + gap * 0.5);
                    } else {
                      b.y2 = Math.max(b.y1 + 12, midY - gap * 0.5);
                      a.y1 = Math.min(a.y2 - 12, midY + gap * 0.5);
                    }
                  } else {
                    const midX = (Math.max(a.x1, b.x1) + Math.min(a.x2, b.x2)) * 0.5;
                    if ((a.x1 + a.x2) <= (b.x1 + b.x2)) {
                      a.x2 = Math.max(a.x1 + 14, midX - gap * 0.5);
                      b.x1 = Math.min(b.x2 - 14, midX + gap * 0.5);
                    } else {
                      b.x2 = Math.max(b.x1 + 14, midX - gap * 0.5);
                      a.x1 = Math.min(a.x2 - 14, midX + gap * 0.5);
                    }
                  }
                }
              }
            }
          }
        }
        separateAll(boxes);

        // Hàm tìm biên mở rộng tối đa cho ô thứ idx mà KHÔNG chạm vào bất kỳ ô nào khác
        function computeSafeBounds(idx) {
          const cur = boxes[idx];
          const baseW = cur.x2 - cur.x1;
          const baseH = cur.y2 - cur.y1;
          // Cho phép nới rộng tối đa mỗi bên ~32px ngang và ~42px dọc nếu xung quanh trống trải
          let minL = Math.max(2, cur.x1 - Math.min(36, Math.max(14, baseW * 0.35)));
          let maxR = Math.min(lw - 2, cur.x2 + Math.min(36, Math.max(14, baseW * 0.35)));
          let minT = Math.max(1, cur.y1 - Math.min(44, Math.max(14, baseH * 0.65)));
          let maxB = Math.min(lh - 1, cur.y2 + Math.min(44, Math.max(14, baseH * 0.65)));

          // Khoá biên ngang trước theo các ô nằm cùng tầm cao
          for (let j = 0; j < boxes.length; j++) {
            if (j === idx) continue;
            const o = boxes[j];
            const vertOverlap = Math.min(cur.y2 + 4, o.y2) - Math.max(cur.y1 - 4, o.y1);
            if (vertOverlap > 0) {
              if (o.x2 <= cur.x1 + 2) minL = Math.max(minL, o.x2 + gap);
              if (o.x1 >= cur.x2 - 2) maxR = Math.min(maxR, o.x1 - gap);
            }
          }

          // Khoá biên dọc theo khoảng ngang mới [minL, maxR]
          for (let j = 0; j < boxes.length; j++) {
            if (j === idx) continue;
            const o = boxes[j];
            const horizOverlap = Math.min(maxR, o.x2) - Math.max(minL, o.x1);
            if (horizOverlap > 0) {
              if (o.y2 <= cur.y1 + 2) minT = Math.max(minT, o.y2 + gap);
              if (o.y1 >= cur.y2 - 2) maxB = Math.min(maxB, o.y1 - gap);
            }
          }

          return {
            minL: Math.min(cur.x1, minL),
            maxR: Math.max(cur.x2, maxR),
            minT: Math.min(cur.y1, minT),
            maxB: Math.max(cur.y2, maxB)
          };
        }

        function findBestFont(span, availW, availH, loPx, hiPx) {
          let lo = loPx, hi = hiPx, best = loPx;
          for (let s = 0; s < 9; s++) {
            const mid = (lo + hi) * 0.5;
            span.style.fontSize = mid.toFixed(2) + "px";
            if (span.scrollWidth <= availW + 0.8 && span.offsetHeight <= availH + 0.8) {
              best = mid;
              lo = mid;
            } else {
              hi = mid;
            }
          }
          span.style.fontSize = best.toFixed(2) + "px";
          return best;
        }

        const comfortableMinPx = Math.max(7.2, 8.8 * Math.min(1.0, state.fontScale));
        const hardMinPx = 4.2;
        const maxPx = Math.max(8.5, state.maxFontPx * state.fontScale);

        // 3. Duyệt từng ô: thử khung gốc trước, nếu chữ bị bé hoặc tràn thì nới mượt ra vùng trống an toàn!
        for (let i = 0; i < boxes.length; i++) {
          const b = boxes[i];
          const el = b.el;
          const span = el.querySelector(".__ct_bubble_txt__");
          if (!span) continue;

          el.style.fontFamily = state.fontFamily;

          let boxW = Math.max(18, b.x2 - b.x1);
          let boxH = Math.max(14, b.y2 - b.y1);
          el.style.width = boxW.toFixed(1) + "px";
          el.style.height = boxH.toFixed(1) + "px";

          let chosen = findBestFont(span, boxW - 4, boxH - 2, hardMinPx, maxPx);
          const overflowsAtChosen = span.scrollWidth > boxW - 3 || span.offsetHeight > boxH - 1;

          // Nếu chữ bị ép nhỏ dưới ngưỡng dễ đọc HOẶC vẫn còn tràn -> nới khung ra vùng trống không va chạm!
          if (chosen < comfortableMinPx || overflowsAtChosen) {
            const safe = computeSafeBounds(i);
            const safeW = Math.max(boxW, safe.maxR - safe.minL);
            const safeH = Math.max(boxH, safe.maxB - safe.minT);

            if (safeW > boxW + 2 || safeH > boxH + 2) {
              // Nới chiều ngang trước để câu Tiếng Việt bớt xuống dòng, sau đó đo chiều cao thực tế cần dùng
              b.x1 = safe.minL;
              b.x2 = safe.maxR;
              boxW = b.x2 - b.x1;
              el.style.width = boxW.toFixed(1) + "px";
              el.style.height = safeH.toFixed(1) + "px";

              chosen = findBestFont(span, boxW - 4, safeH - 2, hardMinPx, maxPx);

              // Co chiều cao khung ôm vừa khít lượng chữ thực tế (không làm hộp trắng to thừa thãi che tranh)
              const neededH = Math.min(safeH, Math.max(boxH, span.offsetHeight + 4));
              const cy = (b.y1 + b.y2) * 0.5;
              let newY1 = cy - neededH * 0.5;
              let newY2 = cy + neededH * 0.5;
              if (newY1 < safe.minT) {
                newY1 = safe.minT;
                newY2 = Math.min(safe.maxB, newY1 + neededH);
              }
              if (newY2 > safe.maxB) {
                newY2 = safe.maxB;
                newY1 = Math.max(safe.minT, newY2 - neededH);
              }
              b.y1 = newY1;
              b.y2 = newY2;
              boxH = Math.max(14, b.y2 - b.y1);
            }
          }

          el.style.left = b.x1.toFixed(1) + "px";
          el.style.top = b.y1.toFixed(1) + "px";
          el.style.width = boxW.toFixed(1) + "px";
          el.style.height = boxH.toFixed(1) + "px";

          // Bảo hiểm cuối cùng: ép hạ từng 0.25px tới khi 100% dòng chữ nằm lọt bên trong khung (KHÔNG BAO GIỜ CẮT MẤT CHỮ!)
          let finalPx = chosen;
          let guard = 0;
          while ((span.offsetHeight > boxH - 1 || span.scrollWidth > boxW - 2) && finalPx > 3.8 && guard < 18) {
            finalPx -= 0.25;
            span.style.fontSize = finalPx.toFixed(2) + "px";
            guard++;
          }
        }
      }

      async function blobToDataURL(blob) {
        return await new Promise((resolve) => {
          const reader = new FileReader();
          reader.onloadend = () => resolve(typeof reader.result === "string" ? reader.result : null);
          reader.onerror = () => resolve(null);
          reader.readAsDataURL(blob);
        });
      }

      async function tryExtractDataURL(el) {
        if (!el) return null;

        // 1. Nếu trang truyện vẽ trên thẻ <canvas> (chống cào / ghép mảnh mảnh scrambled) -> xuất thẳng ảnh đã ghép!
        if (el.tagName === "CANVAS") {
          try {
            const cw = el.width || 0;
            const ch = el.height || 0;
            if (!cw || !ch) return null;
            if (cw <= 1220 && ch <= 14000) {
              return el.toDataURL("image/jpeg", 0.88);
            }
            const scale = Math.min(1180 / cw, 13500 / ch, 1.0);
            const off = document.createElement("canvas");
            off.width = Math.max(32, Math.round(cw * scale));
            off.height = Math.max(32, Math.round(ch * scale));
            off.getContext("2d").drawImage(el, 0, 0, off.width, off.height);
            return off.toDataURL("image/jpeg", 0.87);
          } catch (e) {
            return null;
          }
        }

        const src = el.tagName === "IMG" ? (el.currentSrc || el.src || "") : extractCssBgURL(el);
        if (!src) return null;
        if (src.startsWith("data:image/")) return src;
        if (src.startsWith("blob:")) {
          try {
            const resp = await fetch(src);
            const blob = await resp.blob();
            return await blobToDataURL(blob);
          } catch (e) {}
        }

        // 2. Thử xuất qua <canvas> nội bộ (hỗ trợ cả ảnh truyện dài >15.000px bằng cách thu nhẹ tỷ lệ an toàn)
        if (el.tagName === "IMG") {
          try {
            const nw = el.naturalWidth;
            const nh = el.naturalHeight;
            if (nw && nh) {
              const scale = Math.min(1180 / nw, 13500 / nh, 1.0);
              const cw = Math.max(24, Math.round(nw * scale));
              const ch = Math.max(24, Math.round(nh * scale));
              const canvas = document.createElement("canvas");
              canvas.width = cw;
              canvas.height = ch;
              const ctx = canvas.getContext("2d");
              ctx.drawImage(el, 0, 0, cw, ch);
              return canvas.toDataURL("image/jpeg", 0.86);
            }
          } catch (e) {}
        }

        // 3. Thử lấy từ bộ đệm HTTP của chính WebKit (nếu server mở CORS kèm cookie phiên).
        //    Ghi nhớ ngay các máy chủ chặn CORS để từ tấm ảnh thứ 2 trở đi bỏ qua bước này trong 0ms!
        let imgHost = "";
        const pageHost = (location.hostname || "").toLowerCase();
        try { imgHost = new URL(src, location.href).hostname.toLowerCase(); } catch (e) {}
        if (!imgHost || imgHost === pageHost || !state.corsBlockedHosts.has(imgHost)) {
          try {
            const ctrl = new AbortController();
            const timer = setTimeout(() => ctrl.abort(), 700);
            const resp = await fetch(src, { credentials: "include", cache: "force-cache", signal: ctrl.signal });
            clearTimeout(timer);
            if (resp.ok) {
              const blob = await resp.blob();
              if (blob && blob.size > 1200 && (blob.type || "").startsWith("image/")) {
                return await blobToDataURL(blob);
              }
            }
            if (imgHost && imgHost !== pageHost) {
              state.corsBlockedHosts.add(imgHost);
            }
          } catch (e) {
            if (imgHost && imgHost !== pageHost) {
              state.corsBlockedHosts.add(imgHost);
            }
          }
        }

        return null;
      }

      function enqueueImage(img, force) {
        if (!img || !isElementReady(img)) return;
        if (!isComicImage(img)) return;

        const key = (img.tagName === "IMG" ? (img.currentSrc || img.src) : "") || resolveImageURL(img);
        if (!key) return;

        let rec = state.tracked.get(img);
        if (!rec) {
          const id = "img_" + (++state.reqSeq);
          rec = {
            id,
            key,
            status: "idle",
            layerEl: null,
            bubbles: [],
            usesBandCoverage: false,
            coveredBands: null,
            lastSnapScrollY: null,
            bandSnapCount: 0,
            forceSnapshotNext: false,
            appendSnapshotNext: false
          };
          state.tracked.set(img, rec);
          state.byImageId.set(id, { img, rec });
        } else if (rec.key !== key) {
          rec.key = key;
          rec.status = "idle";
          rec.bubbles = [];
          rec.usesBandCoverage = false;
          rec.coveredBands = null;
          rec.lastSnapScrollY = null;
          rec.bandSnapCount = 0;
          rec.forceSnapshotNext = false;
          rec.appendSnapshotNext = false;
          if (rec.layerEl) rec.layerEl.innerHTML = "";
        }

        // Khung <canvas> trắng trơn / đen trơn không có nét chữ -> đánh dấu xong ngay trong 0ms, không bị kẹt cố dịch!
        if (img.tagName === "CANVAS" && img.__ctSolidBlank && !force) {
          rec.status = "done";
          rec.bubbles = [];
          reportStats();
          return;
        }

        if (!force && (rec.status === "queued" || rec.status === "processing" || rec.status === "done")) {
          return;
        }

        rec.status = "queued";
        ensureLayerForRecord(img, rec);
        if (!rec.appendSnapshotNext) {
          rec.layerEl.innerHTML = `<div class="__ct_spinner_badge__">Chờ dịch...</div>`;
        }

        if (!state.queue.includes(img)) {
          state.queue.push(img);
        }
        pumpQueue();
      }

      async function pumpQueue() {
        if (state.inflightCount >= state.maxInflight || state.queue.length === 0) {
          reportStats();
          return;
        }

        state.queue.sort((a, b) => {
          const ra = a.getBoundingClientRect();
          const rb = b.getBoundingClientRect();
          return Math.abs(ra.top - 100) - Math.abs(rb.top - 100);
        });

        while (state.inflightCount < state.maxInflight && state.queue.length > 0) {
          const img = state.queue.shift();
          const rec = state.tracked.get(img);
          if (!rec || !document.contains(img)) continue;

          rec.status = "processing";
          state.inflightCount++;
          if (rec.layerEl && !rec.appendSnapshotNext) {
            rec.layerEl.innerHTML = `<div class="__ct_spinner_badge__">Đang dịch Offline...</div>`;
          }
          reportStats();

          const wantForceSnap = !!rec.forceSnapshotNext;
          const wantAppendSnap = !!rec.appendSnapshotNext;
          rec.forceSnapshotNext = false;
          rec.appendSnapshotNext = false;

          (async () => {
            const dataUrl = wantForceSnap ? null : await tryExtractDataURL(img);
            if (((rec.key || "").startsWith("blob:") || (rec.key || "").startsWith("canvas://")) && dataUrl) {
              rec.blobDataUrl = dataUrl;
            }
            const rect = img.getBoundingClientRect();
            const nat = getElementNaturalSize(img);
            const urlForFetch = (rec.key || "").startsWith("canvas://") ? "" : rec.key;
            if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.comicTrans) {
              window.webkit.messageHandlers.comicTrans.postMessage({
                type: "translateImage",
                requestId: rec.id,
                imageKey: rec.key,
                imageUrl: urlForFetch,
                pageUrl: location.href,
                dataUrl: dataUrl,
                tagName: img.tagName || "IMG",
                naturalWidth: nat.nw,
                naturalHeight: nat.nh,
                forceSnapshot: wantForceSnap,
                appendBubbles: wantAppendSnap,
                rectX: rect.left,
                rectY: rect.top,
                rectW: rect.width,
                rectH: rect.height,
                viewportW: getViewportWidth(),
                viewportH: getViewportHeight(),
                isMainFrame: (window === window.top)
              });
            }
          })();
        }
      }

      function reportStats() {
        let doneCount = 0;
        let bubbleCount = 0;
        let pendingCount = state.queue.length + state.inflightCount;
        state.tracked.forEach((rec) => {
          if (rec.status === "done") {
            doneCount++;
            bubbleCount += Array.isArray(rec.bubbles) ? rec.bubbles.length : 0;
          }
        });
        if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.comicTrans) {
          window.webkit.messageHandlers.comicTrans.postMessage({
            type: "stats",
            doneCount: doneCount,
            bubbleCount: bubbleCount,
            pendingCount: pendingCount
          });
        }
        checkManualScrollChapterCompletion(doneCount, pendingCount);
      }

      function wakeSingleLazyImage(img) {
        if (!img || img.classList.contains("__ct_ad_hidden__")) return;
        const lazy =
          img.getAttribute("data-src") ||
          img.getAttribute("data-original") ||
          img.getAttribute("data-lazy-src") ||
          img.getAttribute("data-lazy") ||
          img.getAttribute("data-echo") ||
          img.getAttribute("data-url");
        if (
          lazy &&
          (!img.src ||
            img.src.includes("1x1") ||
            img.src.includes("blank") ||
            img.src.includes("spacer") ||
            img.src.includes("loading") ||
            img.naturalWidth <= 16)
        ) {
          try { img.src = new URL(lazy, location.href).href; } catch (e) { img.src = lazy; }
        }
        const lazySrcset = img.getAttribute("data-srcset");
        if (lazySrcset && !img.srcset) {
          img.srcset = lazySrcset;
        }
        img.loading = "eager";
        watchImage(img);
        if (img.complete && img.naturalWidth > 120) {
          enqueueImage(img, false);
        }
      }

      function wakeLazyImagesNearViewport() {
        document.querySelectorAll("img").forEach((img) => {
          const r = img.getBoundingClientRect();
          if (r.top <= window.innerHeight + 2200) {
            wakeSingleLazyImage(img);
          }
        });
      }

      function wakeAllLazyImagesInDocument() {
        document.querySelectorAll("img").forEach(wakeSingleLazyImage);
      }

      function isPotentialLoadingComicImage(img) {
        if (!img || img.tagName !== "IMG") return false;
        if (img.classList.contains("__ct_ad_hidden__")) return false;
        if (img.closest("nav, header, footer, .__ct_ad_hidden__")) return false;
        const url = resolveImageURL(img).toLowerCase();
        if (!url || url.endsWith(".svg") || url.includes("logo") || url.includes("avatar") || isAdURL(url)) {
          return false;
        }
        const hasLazyAttr = !!(
          img.getAttribute("data-src") ||
          img.getAttribute("data-original") ||
          img.getAttribute("data-lazy-src") ||
          img.getAttribute("data-lazy") ||
          img.getAttribute("data-echo") ||
          img.getAttribute("data-url")
        );
        // Nếu thẻ <img> đã tải xong hoàn tất (complete === true) mà kích thước gốc <= 120px và không có link lazy-load
        // -> chắc chắn là ảnh đệm khoảng trống (spacer 1x1) hoặc ảnh lỗi của web, BỎ QUA NGAY 0ms không bao giờ đứng chờ!
        if (img.complete && (img.naturalWidth || 0) <= 120 && !hasLazyAttr) {
          return false;
        }
        const r = img.getBoundingClientRect();
        if (r.width < 140 && r.height < 100 && !hasLazyAttr) return false;
        const now = Date.now();
        if (!img.__ctLoadWaitStart) img.__ctLoadWaitStart = now;
        return (now - img.__ctLoadWaitStart) < 4200;
      }

      // Kiểm toán toàn bộ ảnh truyện (hoặc dải khung hình đang thực sự nằm trên màn hình) để ĐẢM BẢO dịch xong mà KHÔNG BỊ KẸT ở khoảng trống!
      function auditComicImages(limitToActiveBand, allowAutoRetry) {
        let loadingCount = 0;
        let untranslatedCount = 0;
        let doneCount = 0;
        let totalComicCount = 0;
        const viewH = getViewportHeight();

        const candidates = queryComicElements();
        candidates.forEach((img) => {
          if (img.classList && img.classList.contains("__ct_ad_hidden__")) return;
          if (img.closest && img.closest("nav, header, footer, .__ct_ad_hidden__")) return;

          const r = img.getBoundingClientRect();
          // QUAN TRỌNG: Khi đang kiểm tra khung hiện tại để cuộn tiếp, CHỈ xét các phần tử thực sự đã lọt vào màn hình (24px .. viewH - 24px).
          // Tuyệt đối không chờ ảnh nằm mấp mé dưới đáy màn hình (chưa vào viewport nên lazy-loader của web chưa kích hoạt tải)!
          if (limitToActiveBand && (r.bottom <= 24 || r.top >= viewH - 24)) {
            return;
          }

          if (!isElementReady(img)) {
            if (img.tagName === "IMG" && isPotentialLoadingComicImage(img)) {
              loadingCount++;
            } else if (img.tagName === "CANVAS" && r.width >= 180 && r.height >= 130) {
              const now = Date.now();
              if (!img.__ctLoadWaitStart) img.__ctLoadWaitStart = now;
              if (now - img.__ctLoadWaitStart < 3000) loadingCount++;
            }
            return;
          }

          if (!isComicImage(img)) return;
          totalComicCount++;
          enqueueImage(img, false);

          const rec = state.tracked.get(img);
          if (rec && rec.status === "error" && allowAutoRetry && !rec.retriedOnce) {
            rec.retriedOnce = true;
            enqueueImage(img, true);
            untranslatedCount++;
          } else if (!rec || rec.status === "idle" || rec.status === "queued" || rec.status === "processing") {
            untranslatedCount++;
          } else if (rec.status === "done") {
            doneCount++;
          }
        });

        return {
          loadingCount: loadingCount,
          untranslatedCount: untranslatedCount,
          doneCount: doneCount,
          totalComicCount: totalComicCount
        };
      }

      // Phát hiện khi người dùng tự vuốt đọc tới cuối chương & 100% ảnh trên trang đã dịch xong -> báo cho chế độ "Tự lưu"
      function checkManualScrollChapterCompletion(doneCount, pendingCount) {
        if (state.autoPilotTimer) return;
        if (doneCount < 1 || pendingCount > 0) return;
        if (state.manualFinishNotifiedForUrl === location.href) return;

        const docH = Math.max(
          document.documentElement.scrollHeight || 0,
          (document.body && document.body.scrollHeight) || 0
        );
        if (docH < 400) return;

        const scrolledBottom = window.innerHeight + window.scrollY;
        if (scrolledBottom >= docH - Math.max(220, window.innerHeight * 0.45)) {
          const full = auditComicImages(false, false);
          if (full.loadingCount > 0 || full.untranslatedCount > 0 || full.doneCount < 1) {
            return;
          }
          state.manualFinishNotifiedForUrl = location.href;
          if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.comicTrans) {
            window.webkit.messageHandlers.comicTrans.postMessage({
              type: "manualChapterFinished",
              pageUrl: location.href,
              doneCount: full.doneCount
            });
          }
        }
      }

      function stepAutoPilotTick() {
        if (!state.autoPilotActive) return;
        const nowTs = Date.now();
        if (nowTs - state.lastAutoTickTs < 360) return;
        state.lastAutoTickTs = nowTs;

        if (state.adBlock) sweepVisualAds();
        wakeLazyImagesNearViewport();

        const viewH = getViewportHeight();
        const docH = Math.max(
          document.documentElement.scrollHeight || 1,
          (document.body && document.body.scrollHeight) || 1
        );
        const maxScroll = Math.max(1, docH - viewH);
        const curY = Math.max(0, Math.round(window.scrollY || 0));
        if (Math.abs(curY - state.autoPilotLastCheckY) >= 6) {
          state.autoPilotLastCheckY = curY;
          state.autoPilotSameYStallTicks = 0;
        }
        const rawPercent = Math.min(100, Math.round((curY / maxScroll) * 100));
        state.maxAutoPilotScrollY = Math.max(state.maxAutoPilotScrollY, curY);
        state.maxAutoPilotPercent = Math.max(state.maxAutoPilotPercent, rawPercent);
        const percent = state.maxAutoPilotPercent;
        const atBottom = (viewH + curY) >= (docH - 85);

        if (!atBottom) {
          state.autoPilotBottomTicks = 0;
          enqueueUncoveredVisibleSnapshotBands(false);
          const seenAudit = auditComicImages(true, true);
          const allAudit = auditComicImages(false, false);
          const blockingHere = seenAudit.loadingCount + seenAudit.untranslatedCount;

          if (blockingHere > 0) {
            state.autoPilotSameYStallTicks++;
            // Nếu đứng tại một khoảng trống quá ~2 giây mà KHÔNG có ảnh nào đang dịch trong hàng đợi (web chờ sự kiện cuộn mới nhả ảnh) ->
            // tự động nhích nhẹ 56px giống hệt thao tác tay kéo xuống một xíu để trang chạy tiếp!
            if (state.inflightCount === 0 && state.queue.length === 0 && state.autoPilotSameYStallTicks === 4) {
              const nudgeY = Math.min(maxScroll, curY + 56);
              if (nudgeY > curY) {
                window.scrollTo(0, nudgeY);
                try { window.dispatchEvent(new Event("scroll")); } catch (e) {}
              }
            }
            // Bảo hiểm chống kẹt tuyệt đối: không bao giờ kẹt quá ~5 giây tại một điểm!
            if (state.autoPilotSameYStallTicks < 10) {
              if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.comicTrans) {
                window.webkit.messageHandlers.comicTrans.postMessage({
                  type: "autoPilotProgress",
                  phase: "waiting_viewport",
                  percent: percent,
                  scrollY: state.maxAutoPilotScrollY,
                  doneCount: allAudit.doneCount,
                  totalCount: Math.max(allAudit.totalComicCount, seenAudit.totalComicCount),
                  pendingCount: blockingHere
                });
              }
              return;
            }
            state.autoPilotSameYStallTicks = 0;
          } else {
            state.autoPilotSameYStallTicks = 0;
          }

          if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.comicTrans) {
            window.webkit.messageHandlers.comicTrans.postMessage({
              type: "autoPilotProgress",
              phase: "scrolling",
              percent: percent,
              scrollY: state.maxAutoPilotScrollY,
              doneCount: allAudit.doneCount,
              totalCount: allAudit.totalComicCount,
              pendingCount: state.queue.length + state.inflightCount
            });
          }

          const stepPx = Math.max(210, Math.round(viewH * 0.56));
          const targetY = Math.min(maxScroll, curY + stepPx);
          window.scrollTo(0, targetY);
          try { window.dispatchEvent(new Event("scroll")); } catch (e) {}
        } else {
          wakeAllLazyImagesInDocument();
          const refreshedDocH = Math.max(
            document.documentElement.scrollHeight || 1,
            (document.body && document.body.scrollHeight) || 1
          );
          if ((viewH + window.scrollY) < (refreshedDocH - 95)) {
            state.autoPilotBottomTicks = 0;
            const newMax = Math.max(1, refreshedDocH - viewH);
            const nextY = Math.min(newMax, Math.round(window.scrollY + Math.max(210, viewH * 0.56)));
            window.scrollTo(0, nextY);
            try { window.dispatchEvent(new Event("scroll")); } catch (e) {}
            return;
          }

          enqueueUncoveredVisibleSnapshotBands(false);
          const full = auditComicImages(false, true);
          const remaining = full.loadingCount + full.untranslatedCount + state.queue.length + state.inflightCount;

          if (remaining > 0) {
            state.autoPilotBottomTicks = 0;
            if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.comicTrans) {
              window.webkit.messageHandlers.comicTrans.postMessage({
                type: "autoPilotProgress",
                phase: "waiting_final",
                percent: 100,
                scrollY: state.maxAutoPilotScrollY,
                doneCount: full.doneCount,
                totalCount: full.totalComicCount,
                pendingCount: remaining
              });
            }
            return;
          }

          state.autoPilotBottomTicks++;
          if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.comicTrans) {
            window.webkit.messageHandlers.comicTrans.postMessage({
              type: "autoPilotProgress",
              phase: "verifying_done",
              percent: 100,
              scrollY: state.maxAutoPilotScrollY,
              doneCount: full.doneCount,
              totalCount: full.totalComicCount,
              pendingCount: 0
            });
          }

          if (state.autoPilotBottomTicks >= 3) {
            stopAutoPilotScroll();
            if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.comicTrans) {
              window.webkit.messageHandlers.comicTrans.postMessage({
                type: "autoPilotFinished",
                pageUrl: location.href,
                doneCount: full.doneCount,
                totalCount: full.totalComicCount
              });
            }
          }
        }
      }

      function startAutoPilotScroll(resumeFromScrollY) {
        stopAutoPilotScroll();
        state.autoTranslate = true;
        state.autoPilotActive = true;
        state.autoPilotBottomTicks = 0;
        state.lastAutoTickTs = 0;

        const resumeY = Number(resumeFromScrollY) || 0;
        if (resumeY > 15) {
          wakeLazyImagesNearViewport();
          window.scrollTo(0, resumeY);
          try { window.dispatchEvent(new Event("scroll")); } catch (e) {}
          state.maxAutoPilotScrollY = Math.max(state.maxAutoPilotScrollY, Math.round(resumeY));
        } else {
          state.maxAutoPilotScrollY = Math.max(0, Math.round(window.scrollY || 0));
          state.maxAutoPilotPercent = 0;
        }
        wakeLazyImagesNearViewport();

        state.autoPilotTimer = setInterval(stepAutoPilotTick, 520);
      }

      function stopAutoPilotScroll() {
        state.autoPilotActive = false;
        if (state.autoPilotTimer) {
          clearInterval(state.autoPilotTimer);
          state.autoPilotTimer = null;
        }
        state.autoPilotBottomTicks = 0;
      }

      function bubblesSubstantiallyOverlap(a, b) {
        if (!a || !b) return false;
        const ax2 = a.normX + a.normW;
        const ay2 = a.normY + a.normH;
        const bx2 = b.normX + b.normW;
        const by2 = b.normY + b.normH;
        const ix = Math.min(ax2, bx2) - Math.max(a.normX, b.normX);
        const iy = Math.min(ay2, by2) - Math.max(a.normY, b.normY);
        if (ix <= 0 || iy <= 0) return false;
        const inter = ix * iy;
        const areaA = Math.max(0.000001, a.normW * a.normH);
        const areaB = Math.max(0.000001, b.normW * b.normH);
        const minArea = Math.min(areaA, areaB);
        return (inter / minArea) >= 0.34;
      }

      function mergeIncomingBubbles(existingList, incomingList) {
        const merged = Array.isArray(existingList) ? existingList.slice() : [];
        for (const nb of incomingList) {
          if (!nb || !nb.translatedText) continue;
          const overlapIndices = [];
          for (let i = 0; i < merged.length; i++) {
            if (bubblesSubstantiallyOverlap(merged[i], nb)) {
              overlapIndices.push(i);
            }
          }
          if (overlapIndices.length === 0) {
            merged.push(nb);
          } else {
            // Nếu ô mới chụp trọn vẹn hơn ô cũ từng nằm sát mép cắt màn hình (nhiều ký tự gốc hơn), tự nâng cấp lên ô đầy đủ!
            const combinedOldOrigLen = overlapIndices.reduce((acc, idx) => acc + ((merged[idx].originalText || "").length), 0);
            const newOrigLen = (nb.originalText || "").length;
            if (newOrigLen > combinedOldOrigLen + 2) {
              for (let k = overlapIndices.length - 1; k >= 0; k--) {
                merged.splice(overlapIndices[k], 1);
              }
              merged.push(nb);
            }
          }
        }
        return merged;
      }

      // Theo dõi 20 dải ngang hai chiều (cuộn xuống lẫn cuộn ngược lên) trên ảnh chống Hotlink / Canvas để KHÔNG SÓT CHỮ và KHÔNG BAO GIỜ LẶP KẸT TẠI MỘT CHỖ!
      function enqueueUncoveredVisibleSnapshotBands(userForced) {
        const viewH = getViewportHeight();
        const curScrollY = Math.round(window.scrollY || 0);
        let enqueuedCount = 0;

        state.tracked.forEach((rec, el) => {
          if (!rec || rec.status !== "done") return;
          if (!rec.usesBandCoverage || !Array.isArray(rec.coveredBands)) return;
          if (rec.coveredBands.every(Boolean)) return;
          if (!document.contains(el)) return;

          const r = el.getBoundingClientRect();
          if (r.width < 110 || r.height < 40) return;
          if (r.bottom <= 40 || r.top >= viewH - 40) return;

          // Tuyệt đối không bao giờ chụp lặp lại cùng một vị trí cuộn (tránh kẹt vô tận ở các khúc tranh trống không có chữ)!
          if (!userForced && typeof rec.lastSnapScrollY === "number" && Math.abs(curScrollY - rec.lastSnapScrollY) < 36) {
            return;
          }

          const maxAllowedSnaps = Math.max(8, Math.ceil((r.height || 800) / 180));
          if (!userForced && (rec.bandSnapCount || 0) >= maxAllowedSnaps) {
            rec.coveredBands.fill(true);
            return;
          }

          let vStart = 0.0;
          if (r.top < -1) {
            const topInset = Math.min(r.height * 0.08, 36);
            vStart = Math.max(0.0, (topInset - r.top) / r.height);
          }

          let vEnd = 1.0;
          if (r.bottom > viewH + 1) {
            const botInset = Math.min(r.height * 0.08, 36);
            vEnd = Math.min(1.0, (viewH - botInset - r.top) / r.height);
          }

          if (vEnd <= vStart + 0.02) return;

          let foundUncovered = false;
          for (let b = 0; b < rec.coveredBands.length; b++) {
            const bandCenter = (b + 0.5) / rec.coveredBands.length;
            if (bandCenter >= vStart && bandCenter <= vEnd && !rec.coveredBands[b]) {
              foundUncovered = true;
              break;
            }
          }

          if (foundUncovered) {
            rec.lastSnapScrollY = curScrollY;
            rec.bandSnapCount = (rec.bandSnapCount || 0) + 1;
            rec.forceSnapshotNext = true;
            rec.appendSnapshotNext = true;
            enqueueImage(el, true);
            enqueuedCount++;
          }
        });

        return enqueuedCount;
      }

      function renderTranslatedBubbles(payload) {
        state.inflightCount = Math.max(0, state.inflightCount - 1);
        const entry = state.byImageId.get(payload.requestId);
        if (!entry) {
          pumpQueue();
          return;
        }

        const { img, rec } = entry;
        rec.status = payload.errorMessage ? "error" : "done";
        const incoming = payload.bubbles || [];

        if (!payload.errorMessage) {
          if (typeof payload.coveredStartY === "number" && typeof payload.coveredEndY === "number") {
            rec.usesBandCoverage = true;
            if (!Array.isArray(rec.coveredBands) || rec.coveredBands.length !== 20) {
              rec.coveredBands = new Array(20).fill(false);
            }
            if (payload.coveredEndY > payload.coveredStartY + 0.005) {
              for (let b = 0; b < 20; b++) {
                const bandCenter = (b + 0.5) / 20;
                if (bandCenter >= payload.coveredStartY && bandCenter <= payload.coveredEndY) {
                  rec.coveredBands[b] = true;
                }
              }
            }
          } else {
            rec.usesBandCoverage = false;
            rec.coveredBands = null;
          }

          if ((payload.appendBubbles || rec.usesBandCoverage) && Array.isArray(rec.bubbles) && rec.bubbles.length > 0) {
            rec.bubbles = mergeIncomingBubbles(rec.bubbles, incoming);
          } else {
            rec.bubbles = incoming;
          }
        }
        ensureLayerForRecord(img, rec);
        rec.layerEl.innerHTML = "";

        if (payload.errorMessage) {
          rec.autoHealTries = (rec.autoHealTries || 0) + 1;
          if (rec.autoHealTries <= 2) {
            // Tự động thử dịch lại ngầm tối đa 2 lần trước khi báo lỗi đỏ cho người dùng!
            rec.status = "queued";
            const retryBadge = document.createElement("div");
            retryBadge.className = "__ct_spinner_badge__";
            retryBadge.textContent = "Đang tự dịch lại (" + rec.autoHealTries + "/2)...";
            rec.layerEl.appendChild(retryBadge);
            const delayMs = 750 * rec.autoHealTries;
            setTimeout(() => {
              if (document.contains(img) && rec.status !== "done") {
                rec.status = "idle";
                enqueueImage(img, true);
              }
            }, delayMs);
            reportStats();
            pumpQueue();
            return;
          }

          const errBadge = document.createElement("div");
          errBadge.className = "__ct_spinner_badge__";
          errBadge.style.background = "rgba(185, 28, 28, 0.88)";
          errBadge.textContent = payload.engineUsed === "Lỗi tải ảnh"
            ? "Mạng yếu chưa tải được ảnh (bấm Dịch lại)"
            : "Chưa tải gói Offline / Lỗi mạng (bấm Dịch lại)";
          rec.layerEl.appendChild(errBadge);
          reportStats();
          pumpQueue();
          return;
        }

        rec.autoHealTries = 0;

        const frag = document.createDocumentFragment();
        for (const b of rec.bubbles) {
          if (!b.translatedText) continue;

          const el = document.createElement("div");
          el.className = "__ct_bubble__";
          el.dataset.nx = String(b.normX);
          el.dataset.ny = String(b.normY);
          el.dataset.nw = String(b.normW);
          el.dataset.nh = String(b.normH);
          el.style.backgroundColor = b.backgroundHex || "#FFFFFF";
          el.style.color = b.textHex || "#111111";
          el.title = b.originalText || "";

          const span = document.createElement("span");
          span.className = "__ct_bubble_txt__";
          span.textContent = b.translatedText;
          el.appendChild(span);

          frag.appendChild(el);
        }

        rec.layerEl.appendChild(frag);
        positionLayer(img, rec);
        layoutAndFitBubblesInLayer(rec.layerEl);
        reportStats();
        pumpQueue();
        if (rec.usesBandCoverage && state.autoTranslate) {
          setTimeout(() => {
            if (state.autoTranslate) enqueueUncoveredVisibleSnapshotBands(false);
          }, 90);
        }
      }

      const io = new IntersectionObserver((entries) => {
        if (!state.autoTranslate) return;
        for (const entry of entries) {
          if (entry.isIntersecting) {
            const el = entry.target;
            if (isElementReady(el)) {
              enqueueImage(el, false);
            } else if (el.tagName === "CANVAS") {
              setTimeout(() => { if (isElementReady(el)) enqueueImage(el, false); }, 420);
            }
          }
        }
      }, {
        root: null,
        rootMargin: "1000px 0px 2800px 0px",
        threshold: 0.01
      });

      const resizeObserver = new ResizeObserver(() => {
        scheduleSyncAllPositions();
      });

      function watchImage(img) {
        if (!img || img.__ctWatched) return;
        img.__ctWatched = true;
        io.observe(img);
        if (img.tagName === "IMG") {
          img.addEventListener("load", () => {
            sweepVisualAds();
            scheduleSyncAllPositions();
            if (state.autoTranslate) {
              const rect = img.getBoundingClientRect();
              if (rect.bottom >= -1000 && rect.top <= window.innerHeight + 2800) {
                enqueueImage(img, false);
              }
            }
          });
        } else if (img.tagName === "CANVAS") {
          setTimeout(() => {
            if (state.autoTranslate && isElementReady(img)) {
              const rect = img.getBoundingClientRect();
              if (rect.bottom >= -800 && rect.top <= window.innerHeight + 2200) {
                enqueueImage(img, false);
              }
            }
          }, 450);
        }
      }

      function scanDOMForImages() {
        sweepVisualAds();
        queryComicElements().forEach(watchImage);
      }

      const mo = new MutationObserver((mutations) => {
        let added = false;
        for (const m of mutations) {
          if (m.type === "childList") {
            m.addedNodes.forEach((node) => {
              if (node.nodeType === 1) {
                added = true;
                if (node.tagName === "IMG" || node.tagName === "CANVAS") watchImage(node);
                else if (node.querySelectorAll) {
                  node.querySelectorAll("img, canvas, [style*='background-image'], [data-bg]").forEach(watchImage);
                }
              }
            });
          } else if (m.type === "attributes" && m.target && m.target.nodeType === 1) {
            const el = m.target;
            if (el.tagName === "IMG" || el.tagName === "CANVAS" || (el.style && el.style.backgroundImage)) {
              watchImage(el);
              if (state.autoTranslate && isElementReady(el)) {
                const rect = el.getBoundingClientRect();
                if (rect.bottom >= -800 && rect.top <= window.innerHeight + 2600) {
                  enqueueImage(el, false);
                }
              }
            }
          }
        }
        if (added) {
          sweepVisualAds();
          scheduleSyncAllPositions();
          if (state.webTranslate) scheduleWebTextScan(320);
        }
      });

      // =========================================================================
      // BỘ DỊCH CHỮ GIAO DIỆN WEB HTML (MENU, TÊN TRUYỆN, MÔ TẢ, NÚT BẤM, Ô TÌM KIẾM) SANG TIẾNG VIỆT
      // - Ưu tiên dịch phần đang nhìn thấy trên màn hình trước (<0.2s), sau đó dịch tiếp khi cuộn.
      // - Bật/Tắt 1 chạm: trả về nguyên văn chữ gốc tức thì không cần tải lại trang!
      // =========================================================================

      const WEB_TEXT_SKIP_TAGS = new Set([
        "SCRIPT", "STYLE", "NOSCRIPT", "CODE", "PRE", "SVG", "MATH", "TEXTAREA", "HEAD", "TITLE"
      ]);

      const VI_UNIQUE_REGEX = /[ăâđêôơưĂÂĐÊÔƠƯảấầẩẫậắằẳẵặẻẽếềểễệỉịỏốồổỗộớờởỡợủứừửữựỳỷỹỵẢẤẦẨẪẬẮẰẲẴẶẺẼẾỀỂỄỆỈỊỎỐỒỔỖỘỚỜỞỠỢỦỨỪỬỮỰỲỶỸỴ]/;
      const CJK_REGEX = /[\u3040-\u30FF\u3400-\u9FFF\uAC00-\uD7AF]/;
      const ANY_LETTER_OR_CJK_REGEX = /[a-zA-Z\u00C0-\u024F\u3040-\u30FF\u3400-\u9FFF\uAC00-\uD7AF]/;

      function shouldTranslateWebString(trimmed) {
        if (!trimmed || trimmed.length < 1 || trimmed.length > 900) return false;
        if (/^(https?:\/\/|www\.|[a-z0-9._%+-]+@[a-z0-9.-]+)/i.test(trimmed)) return false;
        if (!ANY_LETTER_OR_CJK_REGEX.test(trimmed)) return false;
        if (/^[a-zA-Z]$/.test(trimmed)) return false;
        // Nếu đã là Tiếng Việt sẵn rồi và không lẫn chữ Trung/Hàn/Nhật thì giữ nguyên
        if (!CJK_REGEX.test(trimmed) && VI_UNIQUE_REGEX.test(trimmed)) return false;
        return true;
      }

      function reportWebTextStats() {
        if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.comicTrans) {
          window.webkit.messageHandlers.comicTrans.postMessage({
            type: "webTextStats",
            translating: state.webTextInflight > 0,
            count: state.webTextTrackedNodes.size
          });
        }
      }

      function applyViToTargetItem(target, viCore) {
        if (!target || !viCore) return;
        if (target.kind === "text") {
          const node = target.node;
          if (!node || !node.parentNode) return;
          const fullVi = (node.__ctLeadWS || "") + viCore + (node.__ctTrailWS || "");
          node.__ctLastAppliedVi = fullVi;
          if (node.nodeValue !== fullVi) {
            node.nodeValue = fullVi;
          }
          state.webTextTrackedNodes.add(node);
        } else if (target.kind === "placeholder") {
          const el = target.node;
          if (!el) return;
          el.__ctLastPlaceholderVi = viCore;
          el.setAttribute("placeholder", viCore);
          state.webTextTrackedNodes.add(el);
        } else if (target.kind === "input_val") {
          const el = target.node;
          if (!el) return;
          el.__ctLastInputValVi = viCore;
          el.value = viCore;
          state.webTextTrackedNodes.add(el);
        } else if (target.kind === "doc_title") {
          state.lastAppliedDocTitleVi = viCore;
          document.title = viCore;
          scheduleReportPageState();
        }
      }

      function restoreOriginalWebTexts() {
        if (state.webScanTimer) {
          clearTimeout(state.webScanTimer);
          state.webScanTimer = null;
        }
        state.webPendingBatches.clear();
        state.webTextInflight = 0;

        state.webTextTrackedNodes.forEach((item) => {
          if (!item) return;
          if (item.nodeType === 3) {
            if (typeof item.__ctOrigRaw === "string") {
              item.nodeValue = item.__ctOrigRaw;
            }
            item.__ctLastAppliedVi = null;
          } else if (item.nodeType === 1) {
            if (typeof item.__ctOrigPlaceholder === "string") {
              item.setAttribute("placeholder", item.__ctOrigPlaceholder);
              item.__ctLastPlaceholderVi = null;
            }
            if (typeof item.__ctOrigInputVal === "string") {
              item.value = item.__ctOrigInputVal;
              item.__ctLastInputValVi = null;
            }
          }
        });

        if (state.origDocTitle && document.title === state.lastAppliedDocTitleVi) {
          document.title = state.origDocTitle;
          state.lastAppliedDocTitleVi = "";
          scheduleReportPageState();
        }
        reportWebTextStats();
      }

      function scheduleWebTextScan(delayMs) {
        if (!state.webTranslate || (!state.tabActive && !state.autoPilotActive)) return;
        if (state.webScanTimer) return;
        state.webScanTimer = setTimeout(() => {
          state.webScanTimer = null;
          scanAndTranslateWebDOM();
        }, typeof delayMs === "number" ? delayMs : 260);
      }

      function scanAndTranslateWebDOM() {
        if (!state.webTranslate || !document.body) return;
        if (state.webTextInflight >= 2) {
          scheduleWebTextScan(450);
          return;
        }

        const viewH = getViewportHeight();
        const viewportMap = new Map();
        const offscreenMap = new Map();

        function registerTarget(coreText, targetObj, isNearViewport) {
          const cached = state.webTextCache.get(coreText);
          if (cached) {
            applyViToTargetItem(targetObj, cached);
            return;
          }
          // Tránh gửi trùng câu đang nằm trong các lô đang dịch
          for (const pending of state.webPendingBatches.values()) {
            const idx = pending.strings.indexOf(coreText);
            if (idx !== -1) {
              pending.targetsByIndex[idx].push(targetObj);
              return;
            }
          }
          const bucket = isNearViewport ? viewportMap : offscreenMap;
          const otherBucket = isNearViewport ? offscreenMap : viewportMap;
          if (otherBucket.has(coreText)) {
            if (isNearViewport) {
              const moved = otherBucket.get(coreText);
              otherBucket.delete(coreText);
              moved.push(targetObj);
              viewportMap.set(coreText, moved);
            } else {
              otherBucket.get(coreText).push(targetObj);
            }
            return;
          }
          if (!bucket.has(coreText)) {
            bucket.set(coreText, [targetObj]);
          } else {
            bucket.get(coreText).push(targetObj);
          }
        }

        // 1. Dịch tiêu đề trang (document.title) để thanh Đa Tab cũng hiển thị tên truyện Tiếng Việt!
        const curTitle = (document.title || "").trim();
        if (curTitle && curTitle !== state.lastAppliedDocTitleVi && shouldTranslateWebString(curTitle)) {
          state.origDocTitle = curTitle;
          registerTarget(curTitle, { kind: "doc_title" }, true);
        }

        // 2. Quét toàn bộ Text Node trên trang
        const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
        let tNode;
        while ((tNode = walker.nextNode())) {
          const parent = tNode.parentElement;
          if (!parent || WEB_TEXT_SKIP_TAGS.has(parent.tagName) || parent.isContentEditable) continue;
          if (parent.closest("#__ct_root_layer__, #__ct_zap_banner__, .__ct_ad_hidden__, script, style, noscript, code, pre, svg, textarea")) {
            continue;
          }

          const raw = tNode.nodeValue || "";
          if (tNode.__ctLastAppliedVi && raw === tNode.__ctLastAppliedVi) continue;

          const m = raw.match(/^(\s*)([\s\S]*?)(\s*)$/);
          if (!m) continue;
          const leadWS = m[1] || "";
          const core = (m[2] || "").replace(/\s+/g, " ").trim();
          const trailWS = m[3] || "";
          if (!shouldTranslateWebString(core)) continue;

          tNode.__ctOrigRaw = raw;
          tNode.__ctLeadWS = leadWS;
          tNode.__ctTrailWS = trailWS;
          tNode.__ctOrigCore = core;

          // Lưu chữ gốc lên nút/thẻ <a> để Chế độ 2 (Tự bấm sang trang) vẫn nhận diện được nút "下一话 / Next" sau khi đã dịch sang Tiếng Việt!
          if (core.length <= 28 && (parent.tagName === "A" || parent.tagName === "BUTTON" || parent.closest("a, button"))) {
            const btnEl = (parent.tagName === "A" || parent.tagName === "BUTTON") ? parent : parent.closest("a, button");
            if (btnEl && btnEl.dataset && !btnEl.dataset.ctOrigText) {
              btnEl.dataset.ctOrigText = core;
            }
          }

          const r = parent.getBoundingClientRect();
          if (r.width === 0 && r.height === 0 && parent.tagName !== "OPTION") continue;
          const inView = (r.bottom >= -180 && r.top <= viewH + 650);
          registerTarget(core, { kind: "text", node: tNode }, inView);
        }

        // 3. Quét ô tìm kiếm (placeholder) & nút input
        document.querySelectorAll("input[placeholder], input[type='button'][value], input[type='submit'][value]").forEach((inp) => {
          if (inp.closest("#__ct_root_layer__, #__ct_zap_banner__, .__ct_ad_hidden__")) return;
          const r = inp.getBoundingClientRect();
          const inView = (r.bottom >= -150 && r.top <= viewH + 500);

          const ph = (inp.getAttribute("placeholder") || "").trim();
          if (ph && ph !== inp.__ctLastPlaceholderVi && shouldTranslateWebString(ph)) {
            inp.__ctOrigPlaceholder = ph;
            registerTarget(ph, { kind: "placeholder", node: inp }, inView);
          }

          if ((inp.type === "button" || inp.type === "submit") && inp.value) {
            const val = inp.value.trim();
            if (val && val !== inp.__ctLastInputValVi && shouldTranslateWebString(val)) {
              inp.__ctOrigInputVal = val;
              registerTarget(val, { kind: "input_val", node: inp }, inView);
            }
          }
        });

        const orderedEntries = Array.from(viewportMap.entries()).concat(Array.from(offscreenMap.entries()));
        if (orderedEntries.length === 0) {
          reportWebTextStats();
          return;
        }

        const batchSize = 32;
        let offset = 0;
        while (state.webTextInflight < 2 && offset < orderedEntries.length) {
          const slice = orderedEntries.slice(offset, offset + batchSize);
          offset += batchSize;
          const batchId = "wt_" + (++state.webTextBatchSeq);
          const strings = slice.map((e) => e[0]);
          const targetsByIndex = slice.map((e) => e[1]);

          state.webPendingBatches.set(batchId, { strings, targetsByIndex });
          state.webTextInflight++;
          reportWebTextStats();

          if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.comicTrans) {
            window.webkit.messageHandlers.comicTrans.postMessage({
              type: "translateWebTexts",
              batchId: batchId,
              texts: strings
            });
          }
        }

        if (offset < orderedEntries.length) {
          scheduleWebTextScan(550);
        }
      }

      function applyWebTextTranslationResult(payload) {
        state.webTextInflight = Math.max(0, state.webTextInflight - 1);
        if (!payload || !payload.batchId) {
          reportWebTextStats();
          return;
        }
        const batch = state.webPendingBatches.get(payload.batchId);
        state.webPendingBatches.delete(payload.batchId);
        if (!batch) {
          reportWebTextStats();
          return;
        }

        const translations = Array.isArray(payload.translations) ? payload.translations : [];
        for (let i = 0; i < batch.strings.length; i++) {
          const src = batch.strings[i];
          const vi = (translations[i] || "").trim();
          if (!vi) continue;
          if (state.webTextCache.size > 3000) state.webTextCache.clear();
          state.webTextCache.set(src, vi);

          if (state.webTranslate) {
            const targets = batch.targetsByIndex[i] || [];
            for (const t of targets) {
              applyViToTargetItem(t, vi);
            }
          }
        }

        reportWebTextStats();
        if (state.webTranslate) {
          scheduleWebTextScan(300);
        }
      }

      function scheduleReportPageState() {
        if (state.scrollSaveTimer) clearTimeout(state.scrollSaveTimer);
        state.scrollSaveTimer = setTimeout(() => {
          const curY = Math.max(0, Math.round(window.scrollY || 0));
          if (!state.userTouchedSinceLoad && Date.now() < state.restoringUntilTs && curY + 60 < state.restoreTargetY) {
            return;
          }
          if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.comicTrans) {
            window.webkit.messageHandlers.comicTrans.postMessage({
              type: "pageState",
              url: location.href,
              title: document.title || "",
              scrollY: curY
            });
          }
        }, 420);
      }

      // Xuyên cảm ứng 100% (mọi cú chạm/bấm nút đều ăn thẳng vào web bên dưới),
      // đồng thời hỗ trợ giữ ngón tay 0.45s trên tranh thuần (passive 100%, không chặn bất kỳ nút/link nào) để soi tạm chữ gốc!
      let holdPeekTimer = null;
      let holdStartX = 0;
      let holdStartY = 0;
      let activePeekBubbles = [];

      function clearHoldPeek() {
        if (holdPeekTimer) {
          clearTimeout(holdPeekTimer);
          holdPeekTimer = null;
        }
        if (activePeekBubbles.length > 0) {
          for (const bEl of activePeekBubbles) {
            if (bEl && bEl.classList) bEl.classList.remove("ct-peek");
          }
          activePeekBubbles = [];
        }
      }

      window.addEventListener("touchstart", (ev) => {
        state.userTouchedSinceLoad = true;
        clearHoldPeek();
        if (!state.overlaysVisible || !ev.touches || ev.touches.length !== 1) return;
        const t = ev.target;
        if (t && t.closest && t.closest("a, button, input, select, textarea, label, summary, [role='button'], [role='link'], [onclick]")) {
          return;
        }
        const touch = ev.touches[0];
        holdStartX = touch.clientX;
        holdStartY = touch.clientY;
        holdPeekTimer = setTimeout(() => {
          holdPeekTimer = null;
          if (!state.rootLayer) return;
          const matched = [];
          state.rootLayer.querySelectorAll(".__ct_bubble__").forEach((bEl) => {
            const r = bEl.getBoundingClientRect();
            if (
              r.width > 4 &&
              r.height > 4 &&
              holdStartX >= r.left - 6 &&
              holdStartX <= r.right + 6 &&
              holdStartY >= r.top - 6 &&
              holdStartY <= r.bottom + 6
            ) {
              bEl.classList.add("ct-peek");
              matched.push(bEl);
            }
          });
          activePeekBubbles = matched;
        }, 450);
      }, { passive: true });

      window.addEventListener("touchmove", (ev) => {
        if (!holdPeekTimer || !ev.touches || ev.touches.length !== 1) return;
        const dx = ev.touches[0].clientX - holdStartX;
        const dy = ev.touches[0].clientY - holdStartY;
        if (dx * dx + dy * dy > 100) {
          clearHoldPeek();
        }
      }, { passive: true });

      window.addEventListener("touchend", clearHoldPeek, { passive: true });
      window.addEventListener("touchcancel", clearHoldPeek, { passive: true });

      window.addEventListener("scroll", () => {
        scheduleSyncAllPositions();
        scheduleReportPageState();
        if (state.webTranslate) scheduleWebTextScan(300);
        // Nếu có ảnh dài dùng chế độ chụp trực tiếp khung màn hình (chống Hotlink/Canvas) vừa cuộn lộ phần mới (cả cuộn xuống lẫn cuộn ngược lên) -> chụp dịch nối tiếp tức thì!
        if (state.autoTranslate) {
          enqueueUncoveredVisibleSnapshotBands(false);
        }
        let doneCount = 0;
        state.tracked.forEach((rec) => { if (rec.status === "done") doneCount++; });
        checkManualScrollChapterCompletion(doneCount, state.queue.length + state.inflightCount);
      }, { passive: true });

      window.addEventListener("popstate", scheduleReportPageState);
      window.addEventListener("hashchange", scheduleReportPageState);
      window.addEventListener("resize", scheduleSyncAllPositions, { passive: true });

      function boot() {
        ensureStylesAndRoot();
        scanDOMForImages();
        if (state.webTranslate) scheduleWebTextScan(180);
        mo.observe(document.documentElement, {
          childList: true,
          subtree: true,
          attributes: true,
          attributeFilter: ["src", "srcset", "data-src", "style", "class"]
        });
        setInterval(() => {
          if (!state.tabActive && !state.autoPilotTimer) return;
          if (state.adBlock) sweepVisualAds();
          if (state.autoTranslate && window.__ComicTrans) {
            window.__ComicTrans.translateVisibleNow();
          }
          if (state.webTranslate) {
            scheduleWebTextScan(200);
          }
        }, 1500);
      }

      if (document.readyState === "loading") {
        document.addEventListener("DOMContentLoaded", boot);
      } else {
        boot();
      }

      window.__ComicTrans = {
        applyTranslation: function(payload) {
          renderTranslatedBubbles(payload);
        },
        applyWebTextTranslation: function(payload) {
          applyWebTextTranslationResult(payload);
        },
        translateWebNow: function() {
          state.webTranslate = true;
          scanAndTranslateWebDOM();
        },
        setConfig: function(cfg) {
          if (typeof cfg.autoTranslate === "boolean") {
            state.autoTranslate = cfg.autoTranslate;
            if (state.autoTranslate) this.translateVisibleNow();
          }
          if (typeof cfg.webTranslate === "boolean") {
            const changed = (state.webTranslate !== cfg.webTranslate);
            state.webTranslate = cfg.webTranslate;
            if (state.webTranslate) {
              scheduleWebTextScan(60);
            } else if (changed) {
              restoreOriginalWebTexts();
            }
          }
          if (typeof cfg.overlaysVisible === "boolean") {
            state.overlaysVisible = cfg.overlaysVisible;
            state.tracked.forEach((rec) => {
              if (rec.layerEl) rec.layerEl.classList.toggle("ct-hidden", !state.overlaysVisible);
            });
          }
          if (typeof cfg.adBlock === "boolean") {
            state.adBlock = cfg.adBlock;
            document.documentElement.classList.toggle("__ct_adblock_on__", state.adBlock);
            document.documentElement.setAttribute("data-ct-adblock", state.adBlock ? "1" : "0");
            if (state.adBlock) sweepVisualAds();
          }
          if (typeof cfg.zapMode === "boolean") {
            state.zapMode = cfg.zapMode;
            if (state.zapBanner) state.zapBanner.classList.toggle("show", state.zapMode);
          }
          if (typeof cfg.fontScale === "number" && cfg.fontScale > 0.35) {
            state.fontScale = cfg.fontScale;
          }
          if (typeof cfg.maxFontPx === "number" && cfg.maxFontPx >= 9) {
            state.maxFontPx = cfg.maxFontPx;
          }
          if (typeof cfg.fontFamily === "string" && cfg.fontFamily.length > 0) {
            state.fontFamily = cfg.fontFamily;
          }
          scheduleSyncAllPositions();
        },
        clearZappedAds: function() {
          state.zappedTokens = [];
          saveZapped([]);
          document.querySelectorAll(".__ct_ad_hidden__").forEach((el) => el.classList.remove("__ct_ad_hidden__"));
          sweepVisualAds();
        },
        setLayerHiddenForSnapshot: function(reqId, hidden) {
          const entry = state.byImageId.get(reqId);
          if (entry && entry.rec && entry.rec.layerEl) {
            entry.rec.layerEl.style.visibility = hidden ? "hidden" : "visible";
          }
        },
        getLiveElementRect: function(reqId) {
          const entry = state.byImageId.get(reqId);
          if (!entry || !entry.img || !document.contains(entry.img)) return null;
          const r = entry.img.getBoundingClientRect();
          return {
            rx: r.left,
            ry: r.top,
            rw: r.width,
            rh: r.height,
            vw: getViewportWidth(),
            vh: getViewportHeight()
          };
        },
        translateVisibleNow: function(userForced) {
          wakeLazyImagesNearViewport();
          scanDOMForImages();
          enqueueUncoveredVisibleSnapshotBands(!!userForced);
          const viewH = getViewportHeight();
          const candidates = queryComicElements();
          for (const el of candidates) {
            if (!isElementReady(el)) continue;
            const rect = el.getBoundingClientRect();
            if (rect.bottom >= -400 && rect.top <= viewH + 2600) {
              const rec = state.tracked.get(el);
              if (
                userForced &&
                rec &&
                rec.status === "done" &&
                (!rec.bubbles || rec.bubbles.length === 0) &&
                rect.bottom > 20 &&
                rect.top < viewH - 20
              ) {
                // Nếu người dùng tự bấm nút Dịch trên trang bị chặn tải ngầm (0 chữ) -> ép chụp trực tiếp màn hình thật của khung đó để quét OCR!
                rec.forceSnapshotNext = true;
                rec.appendSnapshotNext = false;
                enqueueImage(el, true);
              } else {
                enqueueImage(el, false);
              }
            }
          }
        },
        onTabActivated: function() {
          state.tabActive = true;
          scheduleSyncAllPositions();
          if (state.autoTranslate) {
            this.translateVisibleNow();
          }
          if (state.webTranslate) {
            scheduleWebTextScan(120);
          }
        },
        onTabDeactivated: function() {
          state.tabActive = false;
          if (!state.autoPilotTimer && state.queue.length > 0) {
            while (state.queue.length > 0) {
              const queuedImg = state.queue.pop();
              const rec = state.tracked.get(queuedImg);
              if (rec && rec.status === "queued") {
                rec.status = "idle";
                if (rec.layerEl) rec.layerEl.innerHTML = "";
              }
            }
            reportStats();
          }
        },
        retranslateAll: function() {
          state.queue = [];
          state.tracked.forEach((rec) => {
            rec.status = "idle";
            rec.bubbles = [];
            rec.usesBandCoverage = false;
            rec.coveredBands = null;
            rec.lastSnapScrollY = null;
            rec.bandSnapCount = 0;
            rec.forceSnapshotNext = false;
            rec.appendSnapshotNext = false;
            rec.autoHealTries = 0;
            if (rec.layerEl) rec.layerEl.innerHTML = "";
          });
          this.translateVisibleNow(true);
        },
        restoreScrollY: function(targetY) {
          const y = Number(targetY) || 0;
          if (y <= 10) return;
          state.userTouchedSinceLoad = false;
          state.restoreTargetY = y;
          state.restoringUntilTs = Date.now() + 2500;
          const jump = () => {
            if (state.userTouchedSinceLoad) return;
            wakeLazyImagesNearViewport();
            window.scrollTo(0, y);
          };
          jump();
          setTimeout(jump, 450);
          setTimeout(jump, 1150);
          setTimeout(jump, 2150);
        },
        startAutoPilot: function(resumeFromScrollY) {
          startAutoPilotScroll(resumeFromScrollY);
        },
        tickAutoPilot: function() {
          if (state.autoPilotActive) {
            stepAutoPilotTick();
          }
        },
        pauseAutoPilot: function() {
          stopAutoPilotScroll();
          const curY = Math.max(0, Math.round(window.scrollY || 0));
          const bestY = Math.max(state.maxAutoPilotScrollY, curY);
          const docH = Math.max(
            document.documentElement.scrollHeight || 1,
            (document.body && document.body.scrollHeight) || 1
          );
          const maxScroll = Math.max(1, docH - window.innerHeight);
          const bestPct = Math.max(state.maxAutoPilotPercent, Math.min(100, Math.round((bestY / maxScroll) * 100)));
          let doneCount = 0;
          state.tracked.forEach((rec) => { if (rec.status === "done") doneCount++; });
          return {
            scrollY: bestY,
            percent: bestPct,
            doneCount: doneCount
          };
        },
        stopAutoPilot: function() {
          stopAutoPilotScroll();
          state.maxAutoPilotScrollY = 0;
          state.maxAutoPilotPercent = 0;
        },
        // Tự động tìm & bấm sang Ảnh mới / Trang mới / Chương mới (hỗ trợ cả web bấm vào ảnh, nút Next, phân trang số 1-2-3, SPA!)
        advanceToNextPageOrImage: function(visitedUrls) {
          const visited = new Set(Array.isArray(visitedUrls) ? visitedUrls : []);
          const curClean = location.href.split("#")[0];
          visited.add(curClean);

          function cleanHref(raw) {
            if (!raw || raw.startsWith("#") || raw.toLowerCase().startsWith("javascript:")) return "";
            try {
              const u = new URL(raw, location.href);
              if (!sameSite(u.hostname, location.hostname)) return "";
              if (isAdURL(u.href)) return "";
              const noHash = u.href.split("#")[0];
              if (visited.has(noHash)) return "";
              return u.href;
            } catch (e) {
              return "";
            }
          }

          function isVisible(el) {
            if (!el || !el.getBoundingClientRect) return false;
            if (el.classList && el.classList.contains("__ct_ad_hidden__")) return false;
            const r = el.getBoundingClientRect();
            return r.width > 4 && r.height > 4;
          }

          const prevExcludeRegex = /(prev|previous|trước|truoc|quay\s*lại|上一|이전|前へ|<<|‹|«|←)/i;
          const nextTextRegex = /(trang\s*sau|trang\s*tiếp|ảnh\s*sau|ảnh\s*tiếp|chương\s*sau|chap\s*sau|chương\s*tiếp|chap\s*tiếp|next\s*page|next\s*chap|next\s*ep|next\s*image|^next$|^next\s*[>›»→]$|^[>›»→]{1,2}$|下一页|下一頁|下一话|下一章|다음\s*페이지|다음\s*화|다음화|^다음$|次のページ|次の話|次へ)/i;
          const nextAttrRegex = /\b(next|page[-_]?next|next[-_]?page|chap[-_]?next|next[-_]?chap|btn[-_]?next|reader[-_]?next|nav[-_]?next)\b/i;

          // 1. Thẻ <link rel="next"> chuẩn trong <head>
          const headNext = document.querySelector("link[rel='next'][href]");
          if (headNext) {
            const url = cleanHref(headNext.getAttribute("href"));
            if (url) {
              location.assign(url);
              return { status: "navigating", url: url };
            }
          }

          // 2. Nút "Hiện toàn bộ ảnh / Load More" nếu trang đang ẩn bớt ảnh
          const loadMoreRegex = /(hiện\s*tất\s*cả|xem\s*tất\s*cả|tải\s*thêm|load\s*all|read\s*all|show\s*all|load\s*more|展开全部|显示全部|전체\s*보기)/i;
          const buttonsAndLinks = Array.from(document.querySelectorAll("button, a, [role='button']"));
          for (const el of buttonsAndLinks) {
            if (!isVisible(el) || el.__ctClickedLoadMore) continue;
            const txt = (el.textContent || "").replace(/\s+/g, " ").trim();
            if (txt.length >= 2 && txt.length <= 24 && loadMoreRegex.test(txt)) {
              el.__ctClickedLoadMore = true;
              el.click();
              return { status: "clicked_in_page", note: "load_more" };
            }
          }

          // 3. Nút hoặc Link "Next / Trang sau / Ảnh tiếp / >" rõ ràng
          let spaNextCandidate = null;
          for (const el of buttonsAndLinks) {
            if (!isVisible(el)) continue;
            const rel = (el.getAttribute("rel") || "").toLowerCase();
            const attrSig = [
              el.id || "",
              typeof el.className === "string" ? el.className : "",
              el.getAttribute("aria-label") || "",
              el.getAttribute("title") || ""
            ].join(" ");
            const txt = (el.textContent || "").replace(/\s+/g, " ").trim();
            const origTxt = (el.dataset && el.dataset.ctOrigText) ? el.dataset.ctOrigText.trim() : "";

            if (prevExcludeRegex.test(txt) || (origTxt && prevExcludeRegex.test(origTxt)) || prevExcludeRegex.test(attrSig)) continue;

            const matchedNext =
              rel === "next" ||
              (txt.length > 0 && txt.length <= 26 && nextTextRegex.test(txt)) ||
              (origTxt.length > 0 && origTxt.length <= 26 && nextTextRegex.test(origTxt)) ||
              nextAttrRegex.test(attrSig);

            if (!matchedNext) continue;

            if (el.tagName === "A") {
              const rawHref = el.getAttribute("href") || "";
              const validUrl = cleanHref(rawHref);
              if (validUrl) {
                location.assign(validUrl);
                return { status: "navigating", url: validUrl };
              }
              if (!spaNextCandidate && (rawHref === "#" || rawHref.toLowerCase().startsWith("javascript:") || el.onclick)) {
                spaNextCandidate = el;
              }
            } else if (!spaNextCandidate) {
              spaNextCandidate = el;
            }
          }

          // 4. Thanh phân trang đánh số [1] [2] [3] -> tìm trang hiện tại N rồi bấm N + 1
          const activePageNodes = Array.from(
            document.querySelectorAll(".active, .current, .selected, [aria-current='page'], .pagination span, .pager span, .page-numbers.current")
          );
          for (const node of activePageNodes) {
            const t = (node.textContent || "").trim();
            if (/^\d{1,4}$/.test(t)) {
              const nextNumStr = String(parseInt(t, 10) + 1);
              for (const el of buttonsAndLinks) {
                if (!isVisible(el)) continue;
                if ((el.textContent || "").trim() === nextNumStr) {
                  if (el.tagName === "A") {
                    const validUrl = cleanHref(el.getAttribute("href") || "");
                    if (validUrl) {
                      location.assign(validUrl);
                      return { status: "navigating", url: validUrl };
                    }
                  }
                  el.click();
                  return { status: "clicked_in_page", note: "page_num_" + nextNumStr };
                }
              }
            }
          }

          if (spaNextCandidate) {
            spaNextCandidate.click();
            return { status: "clicked_in_page", note: "spa_next_btn" };
          }

          // 5. Kiểu phổ biến nhất của web bắt bấm từng ảnh: Bấm trực tiếp vào tấm ảnh truyện!
          const comicImgs = Array.from(document.querySelectorAll("img")).filter(isComicImage);
          if (comicImgs.length >= 1) {
            const mainImg = comicImgs[comicImgs.length - 1];
            const wrapA = mainImg.closest("a");
            if (wrapA) {
              const validUrl = cleanHref(wrapA.getAttribute("href") || "");
              if (validUrl) {
                location.assign(validUrl);
                return { status: "navigating", url: validUrl };
              }
              wrapA.click();
              return { status: "clicked_in_page", note: "wrapped_comic_img" };
            }

            // Nếu trang chỉ có 1-2 ảnh (đặc trưng chế độ đọc lật từng trang SPA không dùng thẻ <a>),
            // giả lập cú chạm vào bên phải tấm ảnh truyện để lật sang ảnh mới!
            if (comicImgs.length <= 2) {
              mainImg.scrollIntoView({ block: "center", behavior: "instant" });
              const r = mainImg.getBoundingClientRect();
              const clickX = r.left + r.width * 0.78;
              const clickY = r.top + r.height * 0.5;
              if (state.rootLayer) state.rootLayer.style.display = "none";
              const targetEl = document.elementFromPoint(clickX, clickY) || mainImg;
              if (state.rootLayer) state.rootLayer.style.display = "";
              ["pointerdown", "mousedown", "pointerup", "mouseup", "click"].forEach((type) => {
                targetEl.dispatchEvent(new MouseEvent(type, {
                  bubbles: true,
                  cancelable: true,
                  view: window,
                  clientX: clickX,
                  clientY: clickY
                }));
              });
              return { status: "clicked_in_page", note: "tap_comic_img_right" };
            }
          }

          return { status: "no_next_found" };
        },
        collectChapterImages: function() {
          const pages = [];
          const seen = new Set();
          const full = auditComicImages(false, false);
          const candidates = queryComicElements();
          for (const img of candidates) {
            if (img.classList && img.classList.contains("__ct_ad_hidden__")) continue;
            const url = resolveImageURL(img);
            if (!url || isAdURL(url)) continue;
            if (!isComicImage(img)) continue;
            if (seen.has(url)) continue;

            const rec = state.tracked.get(img);
            const inlineDataUrl = url.startsWith("data:image/")
              ? url
              : ((url.startsWith("blob:") || url.startsWith("canvas://")) && rec && rec.blobDataUrl ? rec.blobDataUrl : null);
            if ((url.startsWith("blob:") || url.startsWith("canvas://")) && !inlineDataUrl) continue;

            seen.add(url);
            const bubbles = (rec && rec.status === "done" && Array.isArray(rec.bubbles)) ? rec.bubbles : null;
            pages.push({
              url: url,
              dataUrl: inlineDataUrl,
              bubbles: bubbles
            });
          }
          return {
            title: document.title || "Chương truyện Offline",
            pageUrl: location.href,
            remainingWorkCount: full.loadingCount + full.untranslatedCount + state.queue.length + state.inflightCount,
            pages: pages
          };
        }
      };
    })();
    """#
}
