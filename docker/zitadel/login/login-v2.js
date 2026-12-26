// Additions to Zitadel's Login V2 pages, injected by postit-nginx-infra (infra.conf) and served from the
// same origin, so the login's CSP allows them. Loaded in <head>, before the login's own scripts.

// Keeps the chosen theme. Login V2 sets its theme back to "system" each time one of its pages mounts, so a
// choice made on the login name page would be lost on the password page.
(() => {
    const LOGIN_KEY = "cp-theme";
    const OWN_KEY = "postit.login-theme";
    const setItem = Storage.prototype.setItem;
    let theme = "system";
    try {
        const saved = localStorage.getItem(OWN_KEY);
        if (saved === "light" || saved === "dark") theme = saved;
        setItem.call(localStorage, LOGIN_KEY, theme);
    } catch {
        // Storage is blocked: the login then keeps the theme for one page only.
        return;
    }

    // Capture phase: runs before the login's own click handler, so its write below already matches.
    document.addEventListener(
        "click",
        (event) => {
            const label = event.target.closest?.("button")?.ariaLabel ?? "";
            const choice = /^Switch to (system|light|dark) mode$/.exec(label)?.[1];
            if (!choice) return;
            theme = choice;
            setItem.call(localStorage, OWN_KEY, theme);
        },
        true,
    );

    Storage.prototype.setItem = function (key, value) {
        if (this !== localStorage || key !== LOGIN_KEY || value === theme) {
            setItem.call(this, key, value);
            return;
        }
        // A reset, not a choice. The login follows storage events from other tabs, so send it one.
        setItem.call(this, key, theme);
        dispatchEvent(new StorageEvent("storage", { key, newValue: theme }));
    };
})();

// Adds a show/hide eye to every password field. The button goes after the field's label, never around the
// input: React owns that node, and the pages change without a reload.
(() => {
    const EYE = '<path d="M1 12s4-7 11-7 11 7 11 7-4 7-11 7S1 12 1 12z"/><circle cx="12" cy="12" r="3"/>';
    const SLASH = '<path d="M3 3l18 18"/>';

    function attach(input) {
        const label = input.closest("label");
        const host = label?.parentElement;
        if (!host || input.dataset.postitPw) return;
        input.dataset.postitPw = "1";
        input.style.paddingInlineEnd = "44px";
        if (getComputedStyle(host).position === "static") host.style.position = "relative";

        const button = document.createElement("button");
        button.type = "button";
        button.style.cssText =
            "position:absolute;display:grid;place-items:center;width:40px;height:36px;padding:0;background:transparent;border:0;color:inherit;cursor:pointer;transform:translateY(-50%);z-index:2";

        const place = () => {
            const box = input.getBoundingClientRect();
            const parent = host.getBoundingClientRect();
            const rtl = getComputedStyle(input).direction === "rtl";
            button.style.top = `${box.top - parent.top - host.clientTop + box.height / 2}px`;
            button.style.insetInlineEnd = `${(rtl ? box.left - parent.left : parent.right - box.right) + 2}px`;
        };
        const draw = () => {
            const hidden = input.type === "password";
            button.setAttribute("aria-label", hidden ? "Show password" : "Hide password");
            button.innerHTML = `<svg aria-hidden="true" width="20" height="20" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round">${EYE}${hidden ? "" : SLASH}</svg>`;
        };
        button.addEventListener("click", () => {
            input.type = input.type === "password" ? "text" : "password";
            draw();
            input.focus();
        });
        // Submit as a password field again, so password managers recognize and offer to save it.
        input.form?.addEventListener("submit", () => {
            input.type = "password";
            draw();
        });
        draw();
        label.after(button);
        const resize = new ResizeObserver(place);
        resize.observe(input);
        resize.observe(label);
        const cleanup = new MutationObserver(() => {
            if (host.contains(input)) return;
            resize.disconnect();
            cleanup.disconnect();
            button.remove();
        });
        cleanup.observe(host, { childList: true, subtree: true });
    }

    const scan = () => document.querySelectorAll('input[type="password"]').forEach(attach);
    const start = () => {
        new MutationObserver(scan).observe(document.body, { childList: true, subtree: true });
        scan();
    };
    if (document.readyState === "loading") document.addEventListener("DOMContentLoaded", start);
    else start();
})();
