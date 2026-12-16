// Kuberdev site: appearance switch, the working model of the chain, the dark/light
// comparison, the icon picker, the visitor's system, the install tabs, the copy buttons and the
// newest release. No dependencies.
(function () {
  "use strict";
  var root = document.documentElement;

  // ---- appearance: remembered on this device, like the app's own setting
  function setTheme(name) {
    root.dataset.theme = name;
    document.querySelectorAll("[data-set-theme]").forEach(function (b) {
      b.setAttribute("aria-pressed", String(b.dataset.setTheme === name));
    });
    var meta = document.querySelector('meta[name="theme-color"]');
    if (meta) meta.content = name === "light" ? "#f4f3ee" : "#0b0b0a";
    try { localStorage.setItem("kuberdev-theme", name); } catch (e) {}
  }
  document.querySelectorAll("[data-set-theme]").forEach(function (b) {
    b.addEventListener("click", function () { setTheme(b.dataset.setTheme); });
  });
  setTheme(root.dataset.theme === "light" ? "light" : "dark");

  // ---- the chain, one hop at a time. The route and the evidence are the ones in the
  // screenshots: a made-up shop, and the reasons Kuberdev gives for each link.
  var hops = [
    { kind: "Namespace", tag: "prod-use1", title: "web", sub: "3 workloads · 13 pods" },
    { kind: "Deployment", tag: "web", title: "storefront", sub: "8/8 ready · 4.18.2", why: "namespace web contains Deployment/storefront" },
    { kind: "Pod", tag: "web", title: "storefront-t2z8h…4ds2l", sub: "Running · 145m · 374Mi", why: "ownerReference Deployment/storefront" },
    { kind: "Service", tag: "web", title: "storefront", sub: "ClusterIP · 8/8 ready", why: "the service's EndpointSlice lists this pod" },
    { kind: "EndpointSlice", tag: "web", title: "storefront", sub: "8/8 ready", why: "label kubernetes.io/service-name=storefront" },
    { kind: "Ingress", tag: "web", title: "storefront", sub: "shop.acme.example · 1 path", why: "backend storefront:3000 serves /" },
    { kind: "Target group", tag: "aws", title: "k8s-web-storefro-dd08d66721", sub: "8/8 healthy · ip:3000", why: "TargetGroupBinding registers endpoint IPs (target-type ip)" },
    { kind: "Listener rule", tag: "aws", title: "HTTPS:443 /*", sub: "priority 1 · shop.acme.example", why: "rule priority 1 forwards to this target group" },
    { kind: "ALB", tag: "aws", title: "k8s-public-9f3c1a7b2e", sub: "internet-facing · application", why: "rule belongs to the HTTPS:443 listener" },
    { kind: "Route 53", tag: "aws", title: "shop.acme.example", sub: "A · acme.example", why: "alias points at the load balancer's DNS name" }
  ];
  var chain = document.getElementById("demo-chain");
  var evidence = document.getElementById("demo-evidence");
  var open = 1;

  function pad(n) { return (n < 10 ? "0" : "") + n; }

  function draw(focus) {
    chain.textContent = "";
    hops.slice(0, open).forEach(function (h, i) {
      var li = document.createElement("li");
      var last = i === open - 1;
      li.className = "hop" + (last ? " last" : "");
      var k = document.createElement("div"); k.className = "k";
      var a = document.createElement("span"); a.textContent = pad(i + 1) + " · " + h.kind;
      var b = document.createElement("span"); b.textContent = h.tag;
      k.append(a, b);
      var t = document.createElement("div"); t.className = "t"; t.textContent = h.title; t.title = h.title;
      var s = document.createElement("div"); s.className = "s"; s.textContent = h.sub;
      li.append(k, t, s);
      if (i < hops.length - 1) {
        var tab = document.createElement("button");
        tab.type = "button";
        tab.textContent = last ? "+1" : "−";
        tab.setAttribute("aria-label", last ? "Open the next hop after " + h.kind + " " + h.title : "Close everything after " + h.kind + " " + h.title);
        tab.addEventListener("click", function () { open = last ? i + 2 : i + 1; draw(true); });
        li.append(tab);
      }
      chain.append(li);
    });
    evidence.textContent = "";
    var note = document.createElement("b");
    if (open === 1) {
      note.textContent = "1 of 10 open";
      evidence.append(note, " · the chain starts as the namespace alone");
    } else {
      note.textContent = open === hops.length ? "Route complete" : open + " of 10 open";
      evidence.append(note, " · link drawn because: " + hops[open - 1].why);
    }
    if (focus) {
      var tabs = chain.querySelectorAll("button");
      if (tabs.length) tabs[tabs.length - 1].focus({ preventScroll: true });
    }
  }
  document.getElementById("demo-reset").addEventListener("click", function () { open = 1; draw(true); });
  draw(false);

  // ---- dark / light comparison
  var compare = document.getElementById("compare");
  var range = compare.querySelector("input");
  range.addEventListener("input", function () { compare.style.setProperty("--pos", range.value + "%"); });

  // ---- the ten app icons
  var icons = [
    ["01-crowned-helm", "Crowned helm"], ["02-nidhi-pot", "Nidhi pot"], ["03-yantra-cluster", "Yantra cluster"],
    ["04-crowned-k", "Crowned K"], ["05-helm-coin", "Helm coin"], ["06-gada-prompt", "Gada prompt"],
    ["07-topology-crown", "Topology crown"], ["08-padma-seven", "Seven-petal padma"], ["09-kuber-mascot", "Kuber mascot"],
    ["10-hex-hoard", "Hex hoard"]
  ];
  var grid = document.getElementById("icon-grid");
  var iconName = document.getElementById("icon-name");
  function pick(slug, name) {
    var src = "assets/icons/" + slug + ".png";
    document.getElementById("brand-mark").src = src;
    document.getElementById("favicon").href = src;
    grid.querySelectorAll("button").forEach(function (b) { b.setAttribute("aria-pressed", String(b.dataset.slug === slug)); });
    iconName.textContent = name + " ";
    if (slug === "06-gada-prompt") {
      var tag = document.createElement("span"); tag.textContent = "default"; iconName.append(tag);
    }
  }
  icons.forEach(function (it) {
    var b = document.createElement("button");
    b.type = "button"; b.dataset.slug = it[0]; b.title = it[1];
    b.setAttribute("aria-label", it[1]);
    b.setAttribute("aria-pressed", String(it[0] === "06-gada-prompt"));
    var img = document.createElement("img");
    img.src = "assets/icons/" + it[0] + ".png"; img.alt = ""; img.width = 256; img.height = 256; img.loading = "lazy";
    b.append(img);
    b.addEventListener("click", function () { pick(it[0], it[1]); });
    grid.append(b);
  });

  // ---- the visitor's system: on Linux the Linux download leads, and an ARM computer gets the
  // arm64 package. Anything else keeps the page as written, with the Mac first.
  var ua = navigator.userAgent || "";
  var onLinux = /Linux/.test(ua) && !/Android/.test(ua);
  if (onLinux) {
    var mac = document.querySelector('.hero [data-os="mac"]'), linux = document.querySelector('.hero [data-os="linux"]');
    if (mac && linux) {
      mac.classList.remove("primary");
      linux.classList.add("primary");
      mac.parentNode.insertBefore(linux, mac);
      if (/aarch64|arm64|armv8/i.test(ua)) {
        linux.dataset.live = "deb-arm64";
        linux.href = linux.href.replace(/_amd64\.deb$/, "_arm64.deb");
        linux.querySelector("[data-cpu]").textContent = "arm64 .deb";
        document.querySelectorAll("#linux .cmd").forEach(function (c) {
          var code = c.querySelector("code"), copy = c.querySelector("[data-copy]");
          code.textContent = code.textContent.replace("_amd64.deb", "_arm64.deb");
          copy.dataset.copy = copy.dataset.copy.replace("_amd64.deb", "_arm64.deb");
        });
      }
    }
  }

  // ---- install tabs, one per system: the visitor's own first, or the one a link names
  var tabs = document.querySelectorAll('[role="tab"]');
  function pick(id, focus) {
    tabs.forEach(function (t) {
      var on = t.getAttribute("aria-controls") === id;
      t.setAttribute("aria-selected", String(on));
      t.tabIndex = on ? 0 : -1;
      document.getElementById(t.getAttribute("aria-controls")).hidden = !on;
      if (on && focus) t.focus();
    });
  }
  if (tabs.length) {
    tabs.forEach(function (t, i) {
      t.addEventListener("click", function () { pick(t.getAttribute("aria-controls")); });
      t.addEventListener("keydown", function (e) {
        if (e.key !== "ArrowRight" && e.key !== "ArrowLeft") return;
        var next = tabs[(i + (e.key === "ArrowRight" ? 1 : tabs.length - 1)) % tabs.length];
        pick(next.getAttribute("aria-controls"), true);
      });
    });
    var fromLink = function () { var h = location.hash.slice(1); if (h === "mac" || h === "linux") { pick(h); return true; } return false; };
    if (!fromLink()) pick(onLinux ? "linux" : "mac");
    window.addEventListener("hashchange", fromLink);
    // A link to a tab that is already named in the address still has to show it.
    document.querySelectorAll("[data-pick]").forEach(function (a) {
      a.addEventListener("click", function () { pick(a.dataset.pick); });
    });
  }

  // ---- the newest release, from GitHub: the page is right the moment a release is out, before
  // the site itself is published again. Without an answer the page keeps what it was built with.
  if (window.fetch && document.querySelector("[data-live]")) {
    fetch("https://api.github.com/repos/aviralsharmaa/kuberdev/releases/latest", { headers: { Accept: "application/vnd.github+json" } })
      .then(function (r) { return r.ok ? r.json() : null; })
      .then(function (release) {
        var dmg = release && (release.assets || []).filter(function (a) { return /\.dmg$/.test(a.name); })[0];
        if (!dmg || !/^https:\/\/github\.com\/aviralsharmaa\/kuberdev\/releases\/download\//.test(dmg.browser_download_url)) return;
        var mb = (dmg.size / 1e6).toFixed(1);
        var each = function (name, fn) { document.querySelectorAll('[data-live="' + name + '"]').forEach(fn); };
        each("dmg", function (a) { a.href = dmg.browser_download_url; });
        each("dmg-name", function (e) { e.textContent = dmg.name; });
        each("size", function (e) { e.textContent = mb + " MB"; });
        each("version", function (e) { e.textContent = "Kuberdev " + release.tag_name.replace(/^v/, ""); });
        if (/^sha256:[0-9a-f]{64}$/.test(dmg.digest || "")) each("sha256", function (e) { e.textContent = dmg.digest.slice(7); });
        ["amd64", "arm64"].forEach(function (cpu) {
          var deb = (release.assets || []).filter(function (a) { return a.name.slice(-cpu.length - 5) === "_" + cpu + ".deb"; })[0];
          if (deb && /^https:\/\/github\.com\/aviralsharmaa\/kuberdev\/releases\/download\//.test(deb.browser_download_url)) each("deb-" + cpu, function (a) { a.href = deb.browser_download_url; });
        });
      })
      .catch(function () {});
  }

  // ---- copy buttons
  document.querySelectorAll("[data-copy]").forEach(function (b) {
    b.addEventListener("click", function () {
      var done = function () { b.textContent = "Copied"; setTimeout(function () { b.textContent = "Copy"; }, 1600); };
      if (navigator.clipboard) navigator.clipboard.writeText(b.dataset.copy).then(done, function () {});
    });
  });
})();
