(() => {
    const main = document.querySelector("main");
    const blocks = () => main.querySelectorAll("article :is(p, h1, h2, h3, h4, h5, h6, li, pre, figure, table)");
    let revision = 0;
    const bridge = window.webkit.messageHandlers.readerHighlights;
    const saved = Math.max(0, Math.min(1, Number(main.dataset.position) || 0));
    const maximum = () => Math.max(0, document.documentElement.scrollHeight - innerHeight);
    let restoredTop = 0;
    let restoring = true;

    function restoreFraction() {
        if (!restoring) return;
        scrollTo({ top: maximum() * saved, behavior: "instant" });
        restoredTop = scrollY;
    }

    const layout = new ResizeObserver(restoreFraction);
    layout.observe(main);
    function release() {
        restoring = false;
        layout.disconnect();
    }
    for (const type of ["pointerdown", "touchstart", "wheel", "keydown"]) {
        addEventListener(type, release, { capture: true, passive: true, once: true });
    }
    addEventListener("scroll", () => {
        if (restoring && Math.abs(scrollY - restoredTop) <= 1) return;
        release();
        const height = maximum();
        if (height > 0) {
            bridge.postMessage({ kind: "position", value: Math.max(0, Math.min(1, scrollY / height)) });
        }
    }, { passive: true });
    restoreFraction();
    const initialLayout = document.fonts.ready.then(() => {
        restoreFraction();
        return new Promise(resolve => requestAnimationFrame(() => {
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
            if (source) root.dataset.passageBody = source;
            else delete root.dataset.passageBody;
            main.querySelector("header .metadata").innerHTML = metadata;
            const match = quote && Array.from(blocks()).find(node => text(node) === quote);
            if (match) restore({ element: match, top: position.top });
            else scrollTo({ top: y === 0 ? 0 : fraction * maximum(), behavior: "instant" });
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
