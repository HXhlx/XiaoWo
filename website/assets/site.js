// 小蜗官网 · 共用脚本（无依赖）。关掉 JS 页面仍可读，这里只做增强。
(function () {
  const root = document.documentElement;
  const store = {
    get: (k) => { try { return localStorage.getItem(k); } catch { return null; } },
    set: (k, v) => { try { localStorage.setItem(k, v); } catch { /* 隐私模式 */ } },
  };

  // 字号：标准 → 大 → 特大
  const sizes = ["", "lg", "xl"];
  const sizeLabel = { "": "字号 标准", lg: "字号 大", xl: "字号 特大" };
  const applySize = (s) => {
    if (s) root.dataset.size = s; else delete root.dataset.size;
    document.querySelectorAll("[data-action=size]").forEach((b) => {
      b.setAttribute("aria-label", sizeLabel[s] + "，点按切换");
    });
  };
  applySize(store.get("xw-size") || "");

  // 主题：跟随系统 → 深色 → 浅色
  const themes = ["", "dark", "light"];
  const themeLabel = { "": "跟随系统", dark: "深色", light: "浅色" };
  const applyTheme = (t) => {
    if (t) root.dataset.theme = t; else delete root.dataset.theme;
    document.querySelectorAll("[data-action=theme]").forEach((b) => {
      b.textContent = themeLabel[t];
      b.setAttribute("aria-label", "外观：" + themeLabel[t] + "，点按切换");
    });
  };
  applyTheme(store.get("xw-theme") || "");

  document.addEventListener("click", (e) => {
    const btn = e.target.closest("[data-action]");
    if (!btn) return;
    if (btn.dataset.action === "size") {
      const next = sizes[(sizes.indexOf(root.dataset.size || "") + 1) % sizes.length];
      store.set("xw-size", next); applySize(next);
    }
    if (btn.dataset.action === "theme") {
      const next = themes[(themes.indexOf(root.dataset.theme || "") + 1) % themes.length];
      store.set("xw-theme", next); applyTheme(next);
    }
  });

  // 标签页（社区页）：方向键切换，符合 WAI-ARIA tabs 模式
  document.querySelectorAll("[role=tablist]").forEach((list) => {
    const tabs = [...list.querySelectorAll("[role=tab]")];
    const select = (tab, focus) => {
      tabs.forEach((t) => {
        const on = t === tab;
        t.setAttribute("aria-selected", on);
        t.tabIndex = on ? 0 : -1;
        document.getElementById(t.getAttribute("aria-controls")).hidden = !on;
      });
      if (focus) tab.focus();
      history.replaceState(null, "", "#" + tab.dataset.hash);
    };
    tabs.forEach((t, i) => {
      t.addEventListener("click", () => select(t, false));
      t.addEventListener("keydown", (e) => {
        const d = { ArrowRight: 1, ArrowLeft: -1 }[e.key];
        if (d) { e.preventDefault(); select(tabs[(i + d + tabs.length) % tabs.length], true); }
      });
    });
    const fromHash = () => tabs.find((t) => "#" + t.dataset.hash === location.hash);
    select(fromHash() || tabs[0], false);
    window.addEventListener("hashchange", () => { const t = fromHash(); if (t) select(t, false); });
  });

  // 文档：目录筛选 + 滚动高亮
  const filter = document.getElementById("doc-filter");
  if (filter) {
    const links = [...document.querySelectorAll(".docs aside a")];
    filter.addEventListener("input", () => {
      const q = filter.value.trim().toLowerCase();
      links.forEach((a) => { a.parentElement.hidden = q && !a.textContent.toLowerCase().includes(q); });
    });
    const targets = links.map((a) => document.querySelector(a.getAttribute("href"))).filter(Boolean);
    const io = new IntersectionObserver((entries) => {
      entries.forEach((en) => {
        if (!en.isIntersecting) return;
        links.forEach((a) => a.classList.toggle("active", a.getAttribute("href") === "#" + en.target.id));
      });
    }, { rootMargin: "-80px 0px -70% 0px" });
    targets.forEach((t) => io.observe(t));
  }
})();
