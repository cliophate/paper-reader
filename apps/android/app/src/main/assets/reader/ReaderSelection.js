// Paper runs this in the article after ReaderPassage.js. The page's own scripts never run.
globalThis.paperReader = (() => {
    const { anchorPassage, passageText } = globalThis.paperPassage;
    return {
        // The selected passage, or null when the selection isn't article text.
        selection() {
            const root = document.querySelector("main > article");
            const body = root?.dataset.passageBody;
            const selection = getSelection();
            if (!body || !selection?.rangeCount || selection.isCollapsed) return null;
            const projection = passageText(root);
            const position = projection.selection(selection.getRangeAt(0));
            return position && anchorPassage(projection.text, position, body);
        },
        // The highlight under a tap. Links keep their own taps.
        passageAt(x, y) {
            const target = getSelection()?.isCollapsed === false ? null : document.elementFromPoint(x, y);
            return target && !target.closest("a[href]") ? target.closest("mark.paper-passage")?.dataset.passage ?? null : null;
        },
        reveal(id) {
            const target = document.getElementById(id);
            target?.scrollIntoView({ block: "center", behavior: "instant" });
            return Boolean(target);
        },
        footer(label, title) {
            const footer = document.querySelector("main > footer");
            footer.querySelector("span").textContent = label;
            footer.querySelector("strong").textContent = title;
            footer.hidden = !title;
        },
    };
})();
