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

    const markers = new Map();
    function positionMarkers() {
        if (!markers.size) return;
        const right = Math.min(innerWidth - 20, root.getBoundingClientRect().right);
        const positions = [];
        for (const [id, marker] of markers) {
            const rect = ranges.get(id)?.getClientRects()[0];
            if (rect) positions.push({ marker, top: scrollY + rect.top + rect.height / 2 - 12 });
        }
        let bottom = 0;
        for (const { marker, top } of positions.sort((a, b) => a.top - b.top)) {
            marker.style.left = right + "px";
            marker.style.top = Math.max(top, bottom) + "px";
            bottom = Math.max(top, bottom) + 24;
        }
    }
    if (typeof ResizeObserver !== "undefined") new ResizeObserver(positionMarkers).observe(document.body);

    function addMarker(id) {
        const marker = document.createElement("button");
        marker.type = "button";
        marker.className = "paper-note";
        marker.setAttribute("aria-label", "Edit note");
        marker.addEventListener("click", event => {
            if (event.isTrusted) bridge.postMessage({ kind: "note", id });
        });
        document.body.append(marker);
        markers.set(id, marker);
    }

    function snapWords(text, a, b) {
        const start = Math.min(a, b), end = Math.max(a, b);
        if (start < 0 || end > text.length || start === end) return null;
        const segments = new Intl.Segmenter(undefined, { granularity: "word" }).segment(text);
        let first = segments.containing(start), last = segments.containing(end - 1);
        while (first && !first.isWordLike && first.index < end) {
            first = segments.containing(first.index + first.segment.length);
        }
        while (last && !last.isWordLike && last.index >= start) {
            last = segments.containing(last.index - 1);
        }
        if (!first?.isWordLike || !last?.isWordLike || first.index > last.index) return null;
        return { start: first.index, end: last.index + last.segment.length };
    }

    function caret(point) {
        const viewport = window.visualViewport;
        const x = point[0] / (viewport?.scale || 1) + (viewport?.offsetLeft || 0);
        const y = point[1] / (viewport?.scale || 1) + (viewport?.offsetTop || 0);
        const range = document.caretRangeFromPoint(x, y);
        if (!range || !root.contains(range.startContainer) || range.startContainer.nodeType !== Node.TEXT_NODE) return null;
        const rect = range.getBoundingClientRect();
        return x >= rect.left - 24 && x <= rect.right + 24 && y >= rect.top - 10 && y <= rect.bottom + 10 ? range : null;
    }

    function strokeRange(start, end) {
        if (!root.dataset.passageBody || !getSelection()?.isCollapsed) return null;
        let a = caret(start), b = caret(end);
        if (!a || !b) return null;
        if (a.compareBoundaryPoints(Range.START_TO_START, b) > 0) [a, b] = [b, a];
        a.setEnd(b.startContainer, b.startOffset);
        return a;
    }

    function pencil(start, end) {
        CSS.highlights.delete("paper-pencil");
        const range = strokeRange(start, end);
        if (!range) return null;
        const projection = passageText(root);
        const position = projection.selection(range);
        if (!position) return null;
        const snapped = snapWords(projection.text, position.start, position.end);
        return snapped && JSON.stringify(anchorPassage(projection.text, snapped, root.dataset.passageBody));
    }

    function selectionAnchor() {
        const selection = getSelection();
        const body = root.dataset.passageBody;
        if (!body || !selection?.rangeCount || selection.isCollapsed) return null;
        const projection = passageText(root);
        const position = projection.selection(selection.getRangeAt(0));
        if (!position) return null;
        return anchorPassage(projection.text, position, body);
    }

    function selectionState() {
        const selection = getSelection();
        const selected = Boolean(selection?.rangeCount && !selection.isCollapsed);
        const available = Boolean(selected && root.dataset.passageBody &&
            root.contains(selection.getRangeAt(0).commonAncestorContainer));
        return { selected, available };
    }

    let lastSelected;
    let lastAvailable;
    document.addEventListener("selectionchange", () => {
        const { selected, available } = selectionState();
        if (selected === lastSelected && available === lastAvailable) return;
        lastSelected = selected;
        lastAvailable = available;
        bridge.postMessage({ kind: "selection", selected, available });
    });

    document.addEventListener("click", event => {
        if (event.target.closest?.("button.paper-note")) return;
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
        pencil, snapWords, positionMarkers, selectionState,
        preview(start, end) {
            const range = start && strokeRange(start, end);
            if (range) CSS.highlights.set("paper-pencil", new Highlight(range));
            else CSS.highlights.delete("paper-pencil");
        },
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
                // Let WebKit commit the scrolled tiles before the native cover comes off.
                if (visible()) {
                    await frame();
                    if (visible()) return true;
                }
            }
            return false;
        },
        takeSelection() {
            const anchor = selectionAnchor();
            if (anchor && anchor.quote.exact.length <= 32000) getSelection().removeAllRanges();
            return anchor && JSON.stringify(anchor);
        },
        render(items) {
            CSS.highlights.delete("paper-pencil");
            for (const marker of markers.values()) marker.remove();
            markers.clear();
            ranges.clear();
            firstID = null;
            if (chip?.parentElement) {
                chip.parentElement.hidden = !items.length;
                const notes = items.reduce((count, item) => count + (item.noteCount ?? 0), 0);
                let label = items.length === 1 ? "1 highlight" : items.length + " highlights";
                if (notes) label += notes === 1 ? ", 1 note" : ", " + notes + " notes";
                if (chip.textContent !== label) chip.textContent = label;
            }
            let firstStart = Infinity;
            if (!items.length) {
                CSS.highlights.set("paper-passages", new Highlight());
                return 0;
            }
            const projection = passageText(root);
            const index = passageIndex(projection.text);
            for (const { id, anchor, noteCount } of items) {
                const position = locatePassage(index, root.dataset.passageBody, anchor);
                const range = position && projection.range(position);
                if (!range) continue;
                ranges.set(id, range);
                if (noteCount > 0) addMarker(id);
                if (position.start < firstStart) {
                    firstStart = position.start;
                    firstID = id;
                }
            }
            positionMarkers();
            CSS.highlights.set("paper-passages", new Highlight(...ranges.values()));
            return CSS.highlights.get("paper-passages").size;
        }
    };
})();
