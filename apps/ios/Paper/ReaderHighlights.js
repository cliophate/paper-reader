(() => {
    const root = document.querySelector("main > article");
    if (!root) return;

    const { anchorPassage, locatePassage, passageIndex, passageText } = globalThis.paperPassage;
    const ranges = new Map();
    const bridge = window.webkit.messageHandlers.readerHighlights;

    const chip = document.querySelector("main > header > .labels button[data-highlights]");
    let firstID;
    chip?.addEventListener?.("click", event => {
        if (event.isTrusted) bridge.postMessage({ kind: "firstHighlight", id: firstID });
    });

    function selectionAnchor() {
        const selection = getSelection();
        const body = root.dataset.passageBody;
        if (!body || !selection?.rangeCount || selection.isCollapsed) return null;
        const projection = passageText(root);
        const position = projection.selection(selection.getRangeAt(0));
        if (!position) return null;
        return anchorPassage(projection.text, position, body);
    }

    let lastSelected;
    let lastAvailable;
    document.addEventListener("selectionchange", () => {
        const selection = getSelection();
        const selected = Boolean(selection?.rangeCount && !selection.isCollapsed);
        const available = Boolean(selected && root.dataset.passageBody &&
            root.contains(selection.getRangeAt(0).commonAncestorContainer));
        if (selected === lastSelected && available === lastAvailable) return;
        lastSelected = selected;
        lastAvailable = available;
        bridge.postMessage({ kind: "selection", selected, available });
    });

    document.addEventListener("click", event => {
        if (!ranges.size || !event.isTrusted || !getSelection()?.isCollapsed ||
            event.composedPath().some(node => node.matches?.("a[href]"))) return;
        for (const [id, range] of ranges) {
            for (const rect of range.getClientRects()) {
                if (event.clientX < rect.left || event.clientX > rect.right ||
                    event.clientY < rect.top || event.clientY > rect.bottom) continue;

                event.preventDefault();
                const viewport = window.visualViewport;
                bridge.postMessage({
                    kind: "tap", id,
                    x: (event.clientX - (viewport?.offsetLeft || 0)) * (viewport?.scale || 1),
                    y: (event.clientY - (viewport?.offsetTop || 0)) * (viewport?.scale || 1)
                });
                return;
            }
        }
    }, true);

    globalThis.paperHighlights = {
        async reveal(anchor) {
            await paperAppearance.initialLayout;
            await document.fonts.ready;
            const projection = passageText(root);
            const position = locatePassage(passageIndex(projection.text), root.dataset.passageBody, anchor);
            const range = position && projection.range(position);
            if (!range) return false;
            paperAppearance.releaseRestoration();
            const frame = () => new Promise(resolve => requestAnimationFrame(resolve));
            const visible = () => {
                const rect = range.getBoundingClientRect();
                return rect.height > 0 && rect.top >= 0 && rect.top < innerHeight;
            };
            await frame();
            for (let attempt = 0; attempt < 2; attempt++) {
                const top = scrollY + range.getBoundingClientRect().top - innerHeight / 4;
                scrollTo({ top, behavior: "instant" });
                await frame();
                if (visible()) return true;
            }
            return false;
        },
        takeSelection() {
            const anchor = selectionAnchor();
            if (anchor && anchor.quote.exact.length <= 32000) getSelection().removeAllRanges();
            return anchor && JSON.stringify(anchor);
        },
        render(items) {
            ranges.clear();
            firstID = null;
            if (chip?.parentElement) {
                chip.parentElement.hidden = !items.length;
                chip.textContent = items.length === 1 ? "1 highlight" : items.length + " highlights";
            }
            let firstStart = Infinity;
            if (!items.length) {
                CSS.highlights.set("paper-passages", new Highlight());
                return 0;
            }
            const projection = passageText(root);
            const index = passageIndex(projection.text);
            for (const { id, anchor } of items) {
                const position = locatePassage(index, root.dataset.passageBody, anchor);
                const range = position && projection.range(position);
                if (!range) continue;
                ranges.set(id, range);
                if (position.start < firstStart) {
                    firstStart = position.start;
                    firstID = id;
                }
            }
            CSS.highlights.set("paper-passages", new Highlight(...ranges.values()));
            return CSS.highlights.get("paper-passages").size;
        }
    };
})();
