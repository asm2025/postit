// Adds postit's system / light / dark theme switcher to Zitadel's built-in login pages.
// Uses Zitadel's native `mode` cookie (path=/) as the single source of truth so switching
// mid-login persists into the server-rendered next step without flashing or reverting.
// Injected by postit-nginx-infra (infra.conf); served from the same origin so CSP allows it.
(function () {
    var NS = "http://www.w3.org/2000/svg";
    var COOKIE_NAME = "mode";
    var COOKIE_DAYS = 365;
    var MEDIA_QUERY = "(prefers-color-scheme: dark)";

    // Exact geometry from lucide-react Monitor, Sun, and Moon icons.
    var OPTIONS = [
        {
            value: "system",
            label: "System theme",
            nodes: [
                ["rect", { width: "20", height: "14", x: "2", y: "3", rx: "2" }],
                ["line", { x1: "8", x2: "16", y1: "21", y2: "21" }],
                ["line", { x1: "12", x2: "12", y1: "17", y2: "21" }]
            ]
        },
        {
            value: "light",
            label: "Light theme",
            nodes: [
                ["circle", { cx: "12", cy: "12", r: "4" }],
                ["path", { d: "M12 2v2" }],
                ["path", { d: "M12 20v2" }],
                ["path", { d: "m4.93 4.93 1.41 1.41" }],
                ["path", { d: "m17.66 17.66 1.41 1.41" }],
                ["path", { d: "M2 12h2" }],
                ["path", { d: "M20 12h2" }],
                ["path", { d: "m6.34 17.66-1.41 1.41" }],
                ["path", { d: "m19.07 4.93-1.41 1.41" }]
            ]
        },
        {
            value: "dark",
            label: "Dark theme",
            nodes: [
                [
                    "path",
                    {
                        d: "M20.985 12.486a9 9 0 1 1-9.473-9.472c.405-.022.617.46.402.803a6 6 0 0 0 8.268 8.268c.344-.215.825-.004.803.401"
                    }
                ]
            ]
        }
    ];

    function buildIcon(nodes) {
        var svg = document.createElementNS(NS, "svg");
        svg.setAttribute("viewBox", "0 0 24 24");
        svg.setAttribute("aria-hidden", "true");
        for (var i = 0; i < nodes.length; i++) {
            var el = document.createElementNS(NS, nodes[i][0]);
            var attrs = nodes[i][1];
            for (var key in attrs) {
                if (Object.prototype.hasOwnProperty.call(attrs, key)) {
                    el.setAttribute(key, attrs[key]);
                }
            }
            svg.appendChild(el);
        }
        return svg;
    }

    function getCookie(cname) {
        var name = cname + "=";
        var raw = document.cookie || "";
        var decoded = raw;
        try {
            decoded = decodeURIComponent(raw);
        } catch (e) {
            /* leave raw cookie string if decoding fails */
        }
        var parts = decoded.split(";");
        for (var i = 0; i < parts.length; i++) {
            var part = parts[i];
            while (part.charAt(0) === " ") {
                part = part.substring(1);
            }
            if (part.indexOf(name) === 0) {
                return part.substring(name.length, part.length);
            }
        }
        return "";
    }

    function setModeCookie(value) {
        var d = new Date();
        d.setTime(d.getTime() + COOKIE_DAYS * 24 * 60 * 60 * 1000);
        var cookie = COOKIE_NAME + "=" + value + "; expires=" + d.toUTCString() + "; path=/; SameSite=Lax";
        if (window.location && window.location.protocol === "https:") {
            cookie += "; Secure";
        }
        document.cookie = cookie;
    }

    function readTheme() {
        var value = getCookie(COOKIE_NAME);
        if (value === "light" || value === "dark") {
            return value;
        }
        return "system";
    }

    function mediaQuery() {
        if (typeof window.matchMedia !== "function") {
            return null;
        }
        return window.matchMedia(MEDIA_QUERY);
    }

    function prefersDark() {
        var mq = mediaQuery();
        return Boolean(mq && mq.matches);
    }

    function init() {
        if (!document.body || document.querySelector(".postit-theme-switcher")) {
            return;
        }

        var group = document.createElement("div");
        group.className = "postit-theme-switcher";
        group.setAttribute("role", "group");
        group.setAttribute("aria-label", "Theme");

        var buttons = {};
        var current = readTheme();

        function applyTheme(theme, persist) {
            var dark = theme === "dark" || (theme === "system" && prefersDark());
            var root = document.documentElement;
            if (dark) {
                root.classList.remove("lgn-light-theme");
                root.classList.add("lgn-dark-theme");
            } else {
                root.classList.remove("lgn-dark-theme");
                root.classList.add("lgn-light-theme");
            }
            if (persist) {
                if (theme === "light" || theme === "dark") {
                    setModeCookie(theme);
                } else {
                    setModeCookie(dark ? "auto-dark" : "auto-light");
                }
            }
            for (var i = 0; i < OPTIONS.length; i++) {
                var value = OPTIONS[i].value;
                buttons[value].setAttribute("aria-pressed", theme === value ? "true" : "false");
            }
        }

        for (var i = 0; i < OPTIONS.length; i++) {
            (function (option) {
                var btn = document.createElement("button");
                btn.type = "button";
                btn.className = "postit-theme-btn";
                btn.setAttribute("aria-label", option.label);
                btn.setAttribute("aria-pressed", "false");
                btn.appendChild(buildIcon(option.nodes));
                btn.addEventListener("click", function () {
                    current = option.value;
                    applyTheme(current, true);
                });
                buttons[option.value] = btn;
                group.appendChild(btn);
            })(OPTIONS[i]);
        }

        document.body.appendChild(group);
        applyTheme(current, false);

        var mq = mediaQuery();
        if (mq) {
            var onSystemChange = function () {
                if (current === "system") {
                    applyTheme("system", true);
                }
            };
            if (typeof mq.addEventListener === "function") {
                mq.addEventListener("change", onSystemChange);
            } else if (typeof mq.addListener === "function") {
                mq.addListener(onSystemChange);
            }
        }
    }

    if (document.readyState === "loading") {
        document.addEventListener("DOMContentLoaded", init);
    } else {
        init();
    }
})();
