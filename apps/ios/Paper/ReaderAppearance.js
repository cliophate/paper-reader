(() => {
    const main = document.querySelector("main");
    const blocks = () => main.querySelectorAll("article :is(p, h1, h2, h3, h4, h5, h6, li, pre, figure, table)");
    const lead = main.querySelector?.(":scope > .lead[data-src]");
    let leadFailed = false;
    function updateLead() {
        if (!lead?.dataset?.src || leadFailed) return;
        const body = main.querySelector(":scope > article");
        const key = value => {
            try {
                const url = new URL(value, document.baseURI);
                return url.host + url.pathname.replace(/-\d{2,4}x\d{2,4}(?=\.\w+$)/, "");
            } catch { return ""; }
        };
        const target = key(lead.dataset.src);
        const duplicate = [...body.querySelectorAll("img, picture source")].some(node => {
            const sources = (node.getAttribute("srcset") || "").split(",").map(src => src.trim().split(/\s+/)[0]);
            return [node.getAttribute("src"), ...sources].some(src => src && key(src) === target);
        });
        lead.hidden = duplicate;
        if (!duplicate && lead.tagName === "IMG" && !lead.hasAttribute("src")) {
            lead.addEventListener("error", () => {
                leadFailed = true;
                lead.hidden = true;
            });
            lead.src = lead.dataset.src;
        }
    }
    updateLead();
    let revision = 0;
    const bridge = window.webkit.messageHandlers.readerHighlights;
    const saved = Math.max(0, Math.min(1, Number(main.dataset.position) || 0));
    const maximum = () => Math.max(0, document.documentElement.scrollHeight - innerHeight);
    // Scrolling uses the throttled position message. Layout and restoration can
    // move the line without recording a new reading position.
    const next = main.querySelector?.(":scope > footer > button");
    let lastProgress;
    function reportProgress() {
        if (!next) return;
        const height = maximum();
        const value = height > 0 ? Math.max(0, Math.min(1, scrollY / height)) : 0;
        if (value === lastProgress) return;
        lastProgress = value;
        bridge.postMessage({ kind: "progress", value });
    }
    if (next) {
        next.addEventListener("click", event => {
            if (event.isTrusted && !next.parentElement.hidden) {
                bridge.postMessage({ kind: "advance", title: next.querySelector("strong").textContent });
            }
        });
        new ResizeObserver(reportProgress).observe(main);
        addEventListener("resize", reportProgress);
    }

    let restoredTop = 0;
    let restoring = saved > 0;
    const releaseEvents = ["pointerdown", "touchstart", "wheel", "keydown"];

    function restoreFraction() {
        if (!restoring) return;
        scrollTo({ top: maximum() * saved, behavior: "instant" });
        restoredTop = scrollY;
        reportProgress();
    }

    const layout = restoring ? new ResizeObserver(restoreFraction) : null;
    if (layout) layout.observe(main);
    function release() {
        if (!restoring) return;
        restoring = false;
        layout?.disconnect();
        if (typeof removeEventListener === "function") {
            for (const type of releaseEvents) {
                removeEventListener(type, release, { capture: true });
            }
        }
    }
    if (restoring) {
        for (const type of releaseEvents) {
            addEventListener(type, release, { capture: true, passive: true, once: true });
        }
    }

    let lastSentPosition = null;
    let pendingPosition = null;
    let positionTimer = null;
    function postPosition(value) {
        if (value === lastSentPosition) {
            if (value !== lastProgress) reportProgress();
            return;
        }
        lastSentPosition = value;
        lastProgress = value;
        bridge.postMessage({ kind: "position", value });
    }
    function flushPosition() {
        if (positionTimer !== null) {
            clearTimeout(positionTimer);
            positionTimer = null;
        }
        if (pendingPosition !== null) {
            const value = pendingPosition;
            pendingPosition = null;
            postPosition(value);
        }
    }
    function schedulePosition(value) {
        if (typeof setTimeout !== "function") {
            postPosition(value);
            return;
        }
        if (positionTimer === null) {
            postPosition(value);
            positionTimer = setTimeout(() => {
                positionTimer = null;
                if (pendingPosition !== null) {
                    const next = pendingPosition;
                    pendingPosition = null;
                    postPosition(next);
                }
            }, 120);
        } else {
            pendingPosition = value;
        }
    }

    addEventListener("scroll", () => {
        if (restoring && Math.abs(scrollY - restoredTop) <= 1) return;
        release();
        const height = maximum();
        if (height > 0) {
            schedulePosition(Math.max(0, Math.min(1, scrollY / height)));
        }
    }, { passive: true });
    addEventListener("scrollend", flushPosition, { passive: true });
    addEventListener("pagehide", flushPosition, { passive: true });
    restoreFraction();
    const initialLayout = document.fonts.ready.then(() => {
        restoreFraction();
        return new Promise(resolve => requestAnimationFrame(() => {
            reportProgress();
            bridge.postMessage({ kind: "ready" });
            resolve();
        }));
    });

    function readingPosition() {
        if (scrollY <= 0) return null;
        for (const element of blocks()) {
            const rect = element.getBoundingClientRect();
            if (rect.height > 0 && rect.bottom > 0 && rect.top < innerHeight) {
                return { element, top: rect.top };
            }
        }
        return null;
    }

    function restore(position) {
        if (position) {
            scrollBy({ top: position.element.getBoundingClientRect().top - position.top, behavior: "instant" });
        }
    }

    globalThis.paperAppearance = {
        initialLayout,
        releaseRestoration() {
            release();
            ++revision;
        },
        async replaceBody(html, source, metadata) {
            await initialLayout;
            flushPosition();
            release();
            ++revision;
            const y = Math.max(0, scrollY);
            const fraction = y / Math.max(1, maximum());
            const position = readingPosition();
            const text = node => node.textContent.trim().replace(/\s+/g, " ");
            const quote = position && text(position.element);
            const root = main.querySelector(":scope > article");
            getSelection()?.removeAllRanges();
            root.innerHTML = html;
            updateLead();
            if (source) root.dataset.passageBody = source;
            else delete root.dataset.passageBody;
            main.querySelector("header .metadata").innerHTML = metadata;
            let match = null;
            if (quote) {
                for (const node of blocks()) {
                    if (text(node) === quote) {
                        match = node;
                        break;
                    }
                }
            }
            if (match) restore({ element: match, top: position.top });
            else scrollTo({ top: y === 0 ? 0 : fraction * maximum(), behavior: "instant" });
            reportProgress();
        },
        async apply(root, article) {
            // The navigation timeout may fire before the fonts finish loading.
            await initialLayout;
            release();
            const update = ++revision;
            const position = readingPosition();
            // The app sets individual CSSOM properties. The page's nonce-only
            // style policy and blocked page scripts still apply.
            for (const [name, value] of Object.entries(root)) document.documentElement.style.setProperty(name, value);
            for (const [name, value] of Object.entries(article)) main.style.setProperty(name, value);
            restore(position);
            const restored = scrollY;
            await document.fonts.ready;
            if (update === revision && Math.abs(scrollY - restored) < 1) restore(position);
        }
    };
})();
