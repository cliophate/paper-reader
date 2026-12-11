(() => {
    const main = document.querySelector("main");
    const blocks = main.querySelectorAll("article :is(p, h1, h2, h3, h4, h5, h6, li, pre, figure, table)");
    let revision = 0;

    function readingPosition() {
        if (scrollY <= 0) return null;
        for (const element of blocks) {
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
        async apply(root, article) {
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
