(() => {
    const root = document.querySelector("main > article");
    if (!root) return;

    const { anchorPassage, locatePassage, passageIndex, passageText } = globalThis.paperPassage;
    const ranges = new Map();
    const bridge = window.webkit.messageHandlers.readerHighlights;

    function selectionAnchor() {
        const selection = getSelection();
        const body = root.dataset.passageBody;
        if (!body || !selection?.rangeCount || selection.isCollapsed) return null;
        const projection = passageText(root);
        const position = projection.selection(selection.getRangeAt(0));
        if (!position) return null;
        return anchorPassage(projection.text, position, body);
    }

    document.addEventListener("selectionchange", () => {
        const selection = getSelection();
        bridge.postMessage({
            kind: "selection",
            selected: Boolean(selection?.rangeCount && !selection.isCollapsed),
            available: Boolean(root.dataset.passageBody && selection?.rangeCount && !selection.isCollapsed &&
                root.contains(selection.getRangeAt(0).commonAncestorContainer))
        });
    });

    document.addEventListener("click", event => {
        if (!event.isTrusted || !getSelection()?.isCollapsed || event.target.closest?.("a[href]")) return;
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
            await document.fonts.ready;
            const projection = passageText(root);
            const position = locatePassage(passageIndex(projection.text), root.dataset.passageBody, anchor);
            const range = position && projection.range(position);
            if (!range) return false;
            paperAppearance.releaseRestoration();
            const rect = range.getBoundingClientRect();
            scrollBy({ top: rect.top - innerHeight / 4, behavior: "instant" });
            await new Promise(resolve => requestAnimationFrame(resolve));
            return true;
        },
        takeSelection() {
            const anchor = selectionAnchor();
            if (anchor && anchor.quote.exact.length <= 32000) getSelection().removeAllRanges();
            return anchor && JSON.stringify(anchor);
        },
        render(items) {
            ranges.clear();
            const projection = passageText(root);
            const index = passageIndex(projection.text);
            for (const { id, anchor } of items) {
                const position = locatePassage(index, root.dataset.passageBody, anchor);
                const range = position && projection.range(position);
                if (range) ranges.set(id, range);
            }
            CSS.highlights.set("paper-passages", new Highlight(...ranges.values()));
            return CSS.highlights.get("paper-passages").size;
        }
    };
})();
