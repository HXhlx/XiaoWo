// 小蜗官网 · 共用脚本（无依赖）。关掉 JS 页面仍可读，这里只做增强。
(function () {
  const root = document.documentElement;
  const store = {
    get: (k) => { try { return localStorage.getItem(k); } catch { return null; } },
    set: (k, v) => { try { localStorage.setItem(k, v); } catch { /* 隐私模式 */ } },
  };

  // 字号：标准、大、特大。A− 调小一档，A+ 调大一档，到头就停：那个按钮变灰，点了不动。
  // 用 aria-disabled 而不用 disabled：焦点留在按钮上，键盘用户不会跳回页面开头
  const sizes = ["", "lg", "xl"];
  const sizeName = { "": "标准", lg: "大", xl: "特大" };
  const applySize = (s) => {
    if (s) root.dataset.size = s; else delete root.dataset.size;
    const i = sizes.indexOf(s);
    document.querySelectorAll(".size-btns").forEach((g) => g.setAttribute("aria-label", "字号：" + sizeName[s]));
    document.querySelectorAll("[data-action=size-down]").forEach((b) => b.setAttribute("aria-disabled", String(i === 0)));
    document.querySelectorAll("[data-action=size-up]").forEach((b) => b.setAttribute("aria-disabled", String(i === sizes.length - 1)));
  };
  const savedSize = store.get("xw-size");
  applySize(sizes.includes(savedSize) ? savedSize : "");

  // 吸顶导航高度：换行或字号变化时实测 .nav 高度写进 --nav-h，锚点偏移和侧栏吸顶都跟着走。
  // CSS 里已按断点给了兜底值，关掉 JS 也能用；有 JS 时以实测高度为准。
  const nav = document.querySelector(".nav");
  if (nav && "ResizeObserver" in window) {
    const ro = new ResizeObserver(() => {
      root.style.setProperty("--nav-h", Math.round(nav.getBoundingClientRect().height) + "px");
    });
    ro.observe(nav);
  }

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
    if (btn.dataset.action === "size-up" || btn.dataset.action === "size-down") {
      if (btn.getAttribute("aria-disabled") === "true") return;
      const next = sizes[sizes.indexOf(root.dataset.size || "") + (btn.dataset.action === "size-up" ? 1 : -1)];
      if (next === undefined) return;
      store.set("xw-size", next); applySize(next);
    }
    if (btn.dataset.action === "theme") {
      const next = themes[(themes.indexOf(root.dataset.theme || "") + 1) % themes.length];
      store.set("xw-theme", next); applyTheme(next);
    }
  });

  // 视频账号链接：手机上换成 data-phone-href。那是 App 认领的网址：浏览器肯交给 App 时（Chrome），
  // 装了 App 就直接打开 App；不肯的浏览器（小米浏览器）打开平台的手机网页，上面有“打开 App”按钮。
  // 电脑上、关掉 JS 时用 href。不用 intent:// 加计时跳网页：小米浏览器的“是否打开”框页面察觉不到，会被计时冲掉
  const ua = navigator.userAgent;
  const isPhone = /Android|iPhone|iPad|iPod|HarmonyOS/i.test(ua) || (/Macintosh/.test(ua) && navigator.maxTouchPoints > 1);
  if (isPhone) document.querySelectorAll("a[data-phone-href]").forEach((a) => { a.href = a.dataset.phoneHref; });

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

  // 顶栏“文档”下拉：<details> 自己管开合；这里补上点外面、按 Esc、焦点移出时收起
  document.querySelectorAll(".nav details.menu").forEach((menu) => {
    const summary = menu.querySelector("summary");
    document.addEventListener("click", (e) => { if (menu.open && !menu.contains(e.target)) menu.open = false; });
    menu.addEventListener("keydown", (e) => {
      if (e.key === "Escape" && menu.open) { menu.open = false; summary.focus(); }
    });
    menu.addEventListener("focusout", (e) => {
      if (menu.open && e.relatedTarget && !menu.contains(e.relatedTarget)) menu.open = false;
    });
  });

  // 文档目录：电脑上展开，手机上收起；手机上点了目录里的链接就收起
  const toc = document.querySelector(".docs aside .toc");
  if (toc) {
    const narrow = window.matchMedia("(max-width: 860px)");
    const sync = () => { toc.open = !narrow.matches; };
    sync();
    narrow.addEventListener("change", sync);
    toc.addEventListener("click", (e) => { if (narrow.matches && e.target.closest("a")) toc.open = false; });
  }

  // 文档侧栏：有下级的一级目录加箭头，可收起；当前文档所在的那一级默认展开。没有 JS 时全部展开
  const tree = document.querySelector(".docs .tree");
  const nodes = tree ? [...tree.querySelectorAll(":scope > li.node")].filter((n) => n.querySelector(":scope > ul")) : [];
  const setOpen = (node, open) => {
    node.classList.toggle("collapsed", !open);
    const b = node.querySelector(":scope > .node-row > .caret");
    if (b) b.setAttribute("aria-expanded", String(open));
  };
  const holdsCurrent = (node) => !!node.querySelector('a[aria-current="page"]');
  nodes.forEach((node) => {
    const row = node.querySelector(":scope > .node-row");
    const list = node.querySelector(":scope > ul");
    const b = document.createElement("button");
    b.type = "button";
    b.className = "caret";
    b.setAttribute("aria-label", row.textContent.trim() + "：下级目录");
    if (list.id) b.setAttribute("aria-controls", list.id);
    b.addEventListener("click", () => setOpen(node, node.classList.contains("collapsed")));
    row.append(b);
    setOpen(node, holdsCurrent(node));
  });

  // 文档侧栏：筛选。命中的条目和它的上级留下，有命中的一级自动展开；清空后复原
  const filter = document.getElementById("doc-filter");
  if (filter && tree) {
    const items = [...tree.querySelectorAll("li")];

    // 无匹配时的空状态：提示文案 + 「清空」按钮。role=status 让读屏感知结果
    const empty = document.createElement("div");
    empty.className = "tree-empty";
    empty.setAttribute("role", "status");
    empty.setAttribute("aria-live", "polite");
    empty.hidden = true;
    const emptyText = document.createElement("span");
    const clear = document.createElement("button");
    clear.type = "button";
    clear.className = "tree-empty-clear";
    clear.textContent = "清空";
    clear.addEventListener("click", () => {
      filter.value = "";
      filter.dispatchEvent(new Event("input"));
      filter.focus();
    });
    empty.append(emptyText, clear);
    filter.insertAdjacentElement("afterend", empty);

    // 常驻读屏播报区：每次筛选都报出可见条数，空结果也有反馈
    const announce = document.createElement("div");
    announce.className = "sr-only";
    announce.setAttribute("aria-live", "polite");
    filter.insertAdjacentElement("afterend", announce);

    filter.addEventListener("input", () => {
      const raw = filter.value.trim();
      const q = raw.toLowerCase();
      let visible = 0;
      items.forEach((li) => {
        li.hidden = !!q && !li.textContent.toLowerCase().includes(q);
        if (!li.hidden) visible++;
      });
      nodes.forEach((node) => setOpen(node, q ? !node.hidden : holdsCurrent(node)));
      const none = !!q && visible === 0;
      empty.hidden = !none;
      if (none) emptyText.textContent = `没有找到与“${raw}”相关的文档`;
      announce.textContent = !q ? "" : (none ? emptyText.textContent : `找到 ${visible} 个相关文档`);
    });
  }

  // 文档侧栏：滚动时高亮本页正在看的小标题（只管指向本页的链接）
  if (tree && "IntersectionObserver" in window) {
    const norm = (p) => p.replace(/index\.html$/, "");
    const onThisPage = [...tree.querySelectorAll("a")].filter((a) => {
      const u = new URL(a.href);
      return u.hash && norm(u.pathname) === norm(location.pathname);
    });
    const idOf = (a) => decodeURIComponent(new URL(a.href).hash.slice(1));
    const targets = onThisPage.map((a) => document.getElementById(idOf(a))).filter(Boolean);
    const io = new IntersectionObserver((entries) => {
      entries.forEach((en) => {
        if (!en.isIntersecting) return;
        onThisPage.forEach((a) => a.classList.toggle("active", idOf(a) === en.target.id));
      });
    }, { rootMargin: "-80px 0px -70% 0px" });
    targets.forEach((t) => io.observe(t));
  }
})();
