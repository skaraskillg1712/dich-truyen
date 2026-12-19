import Foundation

enum ComicScannerScript {
    static let source: String = #"""
    (function() {
      if (window.__ComicTrans) return;

      const state = {
        autoTranslate: true,
        overlaysVisible: true,
        adBlock: true,
        fontScale: 0.95,
        maxFontPx: 15.0,
        fontFamily: "'Chalkboard SE', 'Arial Rounded MT Bold', -apple-system, sans-serif",
        maxInflight: 3,
        inflightCount: 0,
        reqSeq: 0,
        queue: [],
        tracked: new Map(),
        byImageId: new Map(),
        rootLayer: null,
        syncScheduled: false
      };

      // Khóa window.open & target="_blank" để chống tuyệt đối Tab-Under / Popup
      window.open = function(url) {
        if (!state.adBlock && url) {
          location.href = url;
          return window;
        }
        try {
          if (url) {
            const dest = new URL(url, location.href);
            if (dest.hostname === location.hostname && dest.href.split("#")[0] !== location.href.split("#")[0]) {
              location.href = dest.href;
            }
          }
        } catch (e) {}
        return null;
      };

      const AD_SNIPPETS = [
        "doubleclick.", "googlesyndication.", "popads.", "popcash.", "exoclick.",
        "juicyads.", "propellerads.", "adsterra.", "hilltopads.", "tsyndicate.",
        "onclick", "magsrv.", "realsrv.", "bet88", "8xbet", "okvip", "f8bet",
        "jun88", "new88", "hi88", "mb66", "789bet", "kubet", "shbet", "go88",
        "sunwin", "rikvip", "fb88", "w88", "188bet", "fun88", "shopee.", "shope.ee",
        "lazada.", "itunes.apple.com", "apps.apple.com"
      ];

      function isAdURL(raw) {
        if (!raw) return false;
        const s = String(raw).toLowerCase();
        for (const k of AD_SNIPPETS) {
          if (s.includes(k)) return true;
        }
        return false;
      }

      function sweepVisualAds() {
        if (!state.adBlock || !document.body) return;
        try {
          document.querySelectorAll("a[target='_blank']").forEach((a) => a.removeAttribute("target"));
          document.querySelectorAll("a[href]").forEach((a) => {
            const h = a.getAttribute("href") || "";
            if (isAdURL(h) && a.querySelector("img, video, iframe")) {
              a.classList.add("__ct_ad_hidden__");
            }
          });
          document.querySelectorAll("img").forEach((im) => {
            const s = (im.currentSrc || im.src || "").toLowerCase();
            const r = im.getBoundingClientRect();
            const w = r.width || im.naturalWidth || 0;
            const h = r.height || im.naturalHeight || 0;
            if (isAdURL(s) || (s.includes(".gif") && w >= 200 && h >= 25 && h <= 265 && w >= h * 1.9)) {
              (im.closest("a") || im).classList.add("__ct_ad_hidden__");
            }
          });
          document.querySelectorAll("video").forEach((v) => {
            if ((v.autoplay || v.loop || v.muted) && v.getBoundingClientRect().height < 320) {
              (v.closest("a") || v).classList.add("__ct_ad_hidden__");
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
              overflow: visible !important;
              transition: opacity 0.14s ease !important;
            }
            .__ct_img_layer__.ct-hidden {
              opacity: 0 !important;
              pointer-events: none !important;
            }
            .__ct_bubble__ {
              position: absolute !important;
              transform: translate(-50%, -50%) !important;
              box-sizing: border-box !important;
              display: flex !important;
              align-items: center !important;
              justify-content: center !important;
              text-align: center !important;
              font-weight: 700 !important;
              line-height: 1.15 !important;
              padding: 2px 4px !important;
              border-radius: 7px !important;
              box-shadow: 0 1px 3px rgba(0,0,0,0.18) !important;
              pointer-events: auto !important;
              cursor: pointer !important;
              user-select: none !important;
              -webkit-user-select: none !important;
              overflow: visible !important;
              word-break: break-word !important;
              overflow-wrap: anywhere !important;
              transition: opacity 0.15s ease !important;
            }
            .__ct_bubble__.ct-peek {
              opacity: 0.05 !important;
            }
            .__ct_bubble_txt__ {
              display: block !important;
              width: 100% !important;
              text-align: center !important;
              line-height: 1.15 !important;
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

        if (!state.rootLayer || !document.documentElement.contains(state.rootLayer)) {
          const root = document.createElement("div");
          root.id = "__ct_root_layer__";
          document.documentElement.appendChild(root);
          state.rootLayer = root;
        }
      }

      function resolveImageURL(img) {
        const candidates = [
          img.currentSrc,
          img.src,
          img.getAttribute("data-src"),
          img.getAttribute("data-original"),
          img.getAttribute("data-lazy-src"),
          img.getAttribute("data-echo"),
          img.getAttribute("data-url")
        ];
        for (const raw of candidates) {
          if (raw && typeof raw === "string") {
            const t = raw.trim();
            if (t && !t.startsWith("about:") && !t.includes("1x1") && !t.includes("blank.gif") && !t.includes("spacer.")) {
              try {
                return new URL(t, location.href).href;
              } catch (e) {
                return t;
              }
            }
          }
        }
        return "";
      }

      function isComicImage(img) {
        if (!img || img.tagName !== "IMG") return false;
        if (img.classList.contains("__ct_ad_hidden__")) return false;
        const src = (img.currentSrc || img.src || "").toLowerCase();
        if (!src || src.endsWith(".svg")) return false;
        if (img.closest("nav, header, footer, .__ct_ad_hidden__")) return false;

        const rect = img.getBoundingClientRect();
        const nw = img.naturalWidth || 0;
        const nh = img.naturalHeight || 0;

        if (rect.width > rect.height * 2.1 && rect.height < 260) {
          return false;
        }
        if (rect.width < 200 || rect.height < 200) {
          if (!(nw >= 420 && nh >= 420 && rect.width >= 170)) {
            return false;
          }
        }
        return true;
      }

      function ensureLayerForRecord(img, rec) {
        ensureStylesAndRoot();
        if (!rec.layerEl) {
          const layer = document.createElement("div");
          layer.className = "__ct_img_layer__" + (state.overlaysVisible ? "" : " ct-hidden");
          state.rootLayer.appendChild(layer);
          rec.layerEl = layer;
          resizeObserver.observe(img);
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
              fitAllBubblesInLayer(rec.layerEl);
            }
          });
        });
      }

      // Binary search co chữ vừa khít ô thoại & tự nới nhẹ nếu ô gốc quá bé để không bao giờ mất chữ
      function fitBubbleFont(bubbleEl) {
        const span = bubbleEl.querySelector(".__ct_bubble_txt__");
        if (!span) return;
        const layer = bubbleEl.parentElement;
        if (!layer) return;

        const layerW = layer.clientWidth || 1;
        const layerH = layer.clientHeight || 1;
        const normW = Number(bubbleEl.dataset.nw) || 0.1;
        const normH = Number(bubbleEl.dataset.nh) || 0.05;

        const targetW = Math.max(26, normW * layerW);
        const targetH = Math.max(18, normH * layerH);

        bubbleEl.style.fontFamily = state.fontFamily;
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
            best = mid;
            lo = mid;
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

      function fitAllBubblesInLayer(layerEl) {
        layerEl.querySelectorAll(".__ct_bubble__").forEach(fitBubbleFont);
      }

      async function tryExtractDataURL(img) {
        const src = img.currentSrc || img.src || "";
        if (src.startsWith("data:image/")) return src;
        if (src.startsWith("blob:")) {
          try {
            const resp = await fetch(src);
            const blob = await resp.blob();
            return await new Promise((resolve) => {
              const reader = new FileReader();
              reader.onloadend = () => resolve(typeof reader.result === "string" ? reader.result : null);
              reader.onerror = () => resolve(null);
              reader.readAsDataURL(blob);
            });
          } catch (e) {}
        }
        try {
          const nw = img.naturalWidth;
          const nh = img.naturalHeight;
          if (!nw || !nh) return null;
          const scale = nw > 1200 ? (1200 / nw) : 1.0;
          const cw = Math.round(nw * scale);
          const ch = Math.round(nh * scale);
          if (ch > 15000) return null;
          const canvas = document.createElement("canvas");
          canvas.width = cw;
          canvas.height = ch;
          const ctx = canvas.getContext("2d");
          ctx.drawImage(img, 0, 0, cw, ch);
          return canvas.toDataURL("image/jpeg", 0.86);
        } catch (e) {
          return null;
        }
      }

      function enqueueImage(img, force) {
        if (!img || !img.complete || !(img.naturalWidth > 120)) return;
        if (!isComicImage(img)) return;

        const key = img.currentSrc || img.src || resolveImageURL(img);
        if (!key) return;

        let rec = state.tracked.get(img);
        if (!rec) {
          const id = "img_" + (++state.reqSeq);
          rec = { id, key, status: "idle", layerEl: null, bubbles: [] };
          state.tracked.set(img, rec);
          state.byImageId.set(id, { img, rec });
        } else if (rec.key !== key) {
          rec.key = key;
          rec.status = "idle";
          rec.bubbles = [];
          if (rec.layerEl) rec.layerEl.innerHTML = "";
        }

        if (!force && (rec.status === "queued" || rec.status === "processing" || rec.status === "done")) {
          return;
        }

        rec.status = "queued";
        ensureLayerForRecord(img, rec);
        rec.layerEl.innerHTML = `<div class="__ct_spinner_badge__">Chờ dịch...</div>`;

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
          if (rec.layerEl) {
            rec.layerEl.innerHTML = `<div class="__ct_spinner_badge__">Đang dịch Offline...</div>`;
          }
          reportStats();

          (async () => {
            const dataUrl = await tryExtractDataURL(img);
            if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.comicTrans) {
              window.webkit.messageHandlers.comicTrans.postMessage({
                type: "translateImage",
                requestId: rec.id,
                imageKey: rec.key,
                imageUrl: rec.key,
                pageUrl: location.href,
                dataUrl: dataUrl
              });
            }
          })();
        }
      }

      function reportStats() {
        let doneCount = 0;
        let pendingCount = state.queue.length + state.inflightCount;
        state.tracked.forEach((rec) => {
          if (rec.status === "done") doneCount++;
        });
        if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.comicTrans) {
          window.webkit.messageHandlers.comicTrans.postMessage({
            type: "stats",
            doneCount: doneCount,
            pendingCount: pendingCount
          });
        }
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
        rec.bubbles = payload.bubbles || [];
        ensureLayerForRecord(img, rec);
        rec.layerEl.innerHTML = "";

        if (payload.errorMessage) {
          const errBadge = document.createElement("div");
          errBadge.className = "__ct_spinner_badge__";
          errBadge.style.background = "rgba(185, 28, 28, 0.88)";
          errBadge.textContent = "Lỗi dịch (chạm thử lại)";
          errBadge.style.pointerEvents = "auto";
          errBadge.onclick = (ev) => {
            ev.stopPropagation();
            enqueueImage(img, true);
          };
          rec.layerEl.appendChild(errBadge);
          pumpQueue();
          return;
        }

        const frag = document.createDocumentFragment();
        for (const b of rec.bubbles) {
          if (!b.translatedText) continue;
          const cx = (b.normX + b.normW * 0.5) * 100;
          const cy = (b.normY + b.normH * 0.5) * 100;

          const el = document.createElement("div");
          el.className = "__ct_bubble__";
          el.dataset.nw = String(b.normW);
          el.dataset.nh = String(b.normH);
          el.style.left = cx.toFixed(3) + "%";
          el.style.top = cy.toFixed(3) + "%";
          el.style.backgroundColor = b.backgroundHex || "#FFFFFF";
          el.style.color = b.textHex || "#111111";
          el.title = b.originalText || "";

          const span = document.createElement("span");
          span.className = "__ct_bubble_txt__";
          span.textContent = b.translatedText;
          el.appendChild(span);

          el.addEventListener("click", function(ev) {
            ev.stopPropagation();
            ev.preventDefault();
            el.classList.toggle("ct-peek");
          }, { passive: false });

          frag.appendChild(el);
        }

        rec.layerEl.appendChild(frag);
        positionLayer(img, rec);
        fitAllBubblesInLayer(rec.layerEl);
        reportStats();
        pumpQueue();
      }

      const io = new IntersectionObserver((entries) => {
        if (!state.autoTranslate) return;
        for (const entry of entries) {
          if (entry.isIntersecting) {
            const img = entry.target;
            if (img.complete && img.naturalWidth > 120) {
              enqueueImage(img, false);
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
      }

      function scanDOMForImages() {
        sweepVisualAds();
        document.querySelectorAll("img").forEach(watchImage);
      }

      const mo = new MutationObserver((mutations) => {
        let added = false;
        for (const m of mutations) {
          if (m.type === "childList") {
            m.addedNodes.forEach((node) => {
              if (node.nodeType === 1) {
                added = true;
                if (node.tagName === "IMG") watchImage(node);
                else if (node.querySelectorAll) node.querySelectorAll("img").forEach(watchImage);
              }
            });
          } else if (m.type === "attributes" && m.target && m.target.tagName === "IMG") {
            const img = m.target;
            watchImage(img);
            if (state.autoTranslate && img.complete && img.naturalWidth > 120) {
              const rect = img.getBoundingClientRect();
              if (rect.bottom >= -800 && rect.top <= window.innerHeight + 2600) {
                enqueueImage(img, false);
              }
            }
          }
        }
        if (added) {
          sweepVisualAds();
          scheduleSyncAllPositions();
        }
      });

      window.addEventListener("scroll", scheduleSyncAllPositions, { passive: true });
      window.addEventListener("resize", scheduleSyncAllPositions, { passive: true });

      function boot() {
        ensureStylesAndRoot();
        scanDOMForImages();
        mo.observe(document.documentElement, {
          childList: true,
          subtree: true,
          attributes: true,
          attributeFilter: ["src", "srcset", "data-src", "style", "class"]
        });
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
        setConfig: function(cfg) {
          if (typeof cfg.autoTranslate === "boolean") {
            state.autoTranslate = cfg.autoTranslate;
            if (state.autoTranslate) this.translateVisibleNow();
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
            if (state.adBlock) sweepVisualAds();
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
        translateVisibleNow: function() {
          scanDOMForImages();
          const imgs = Array.from(document.querySelectorAll("img"));
          for (const img of imgs) {
            if (!img.complete || img.naturalWidth <= 120) continue;
            const rect = img.getBoundingClientRect();
            if (rect.bottom >= -600 && rect.top <= window.innerHeight + 2800) {
              enqueueImage(img, false);
            }
          }
        },
        retranslateAll: function() {
          state.queue = [];
          state.tracked.forEach((rec) => {
            rec.status = "idle";
            rec.bubbles = [];
            if (rec.layerEl) rec.layerEl.innerHTML = "";
          });
          this.translateVisibleNow();
        },
        collectChapterImages: function() {
          const urls = [];
          const seen = new Set();
          const imgs = Array.from(document.querySelectorAll("img"));
          for (const img of imgs) {
            if (img.classList.contains("__ct_ad_hidden__")) continue;
            const url = resolveImageURL(img);
            if (!url || url.startsWith("data:") || url.startsWith("blob:") || isAdURL(url)) continue;
            const rect = img.getBoundingClientRect();
            const nw = img.naturalWidth || 0;
            const nh = img.naturalHeight || 0;
            const looksComic =
              (rect.width >= 180 && (rect.height >= 180 || !img.complete)) ||
              (nw >= 380 && nh >= 380) ||
              (!img.complete && !img.closest("nav, header, footer"));
            if (looksComic && !seen.has(url)) {
              seen.add(url);
              urls.push(url);
            }
          }
          return {
            title: document.title || "Chương truyện Offline",
            pageUrl: location.href,
            images: urls
          };
        }
      };
    })();
    """#
}
