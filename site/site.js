// Anonymous click counts (download, Homebrew copy, support), sent to TelemetryDeck
// with a random per-visit ID. No cookies, nothing personal.
var track = (function () {
  var tag = document.getElementById("td"), app = tag && tag.getAttribute("data-app-id");
  if (!app || app === "WEB_APP_ID" || !window.fetch) return function () {};
  var visit;
  try { visit = sessionStorage.getItem("vv") || (sessionStorage.setItem("vv", String(Math.random()).slice(2) + Date.now()), sessionStorage.getItem("vv")); } catch (e) { visit = String(Math.random()).slice(2); }
  var test = /^(localhost|127\.|192\.168\.|10\.)/.test(location.hostname);
  return function (type, where) {
    fetch("https://nom.telemetrydeck.com/v2/namespace/com.codesavan/", {
      method: "POST", keepalive: true, headers: { "Content-Type": "application/json; charset=utf-8" },
      body: JSON.stringify([{ appID: app, clientUser: visit, sessionID: visit, type: type, isTestMode: test,
        payload: { where: where || "", page: location.pathname, referrer: document.referrer ? new URL(document.referrer).hostname : "" } }])
    }).catch(function () {});
  };
})();
// Veylit only runs on a Mac. On a phone, tablet, Windows, Chromebook or Linux a
// click opens a short note instead of downloading a DMG that can't be used.
// A device we can't recognise still gets the download.
var notMac = (function () {
  var ua = navigator.userAgent || "";
  var plat = (navigator.userAgentData && navigator.userAgentData.platform) || navigator.platform || "";
  if (/iPhone|iPod/.test(ua)) return "an iPhone";
  if (/iPad/.test(ua) || (/Mac/.test(plat) && navigator.maxTouchPoints > 1)) return "an iPad";
  if (/Android/i.test(ua)) return "Android";
  if (/Win/.test(plat) || /Windows/.test(ua)) return "Windows";
  if (/CrOS/.test(ua)) return "a Chromebook";
  if (/Linux/i.test(plat) || /Linux/.test(ua)) return "Linux";
  return "";
})();
var note = document.getElementById("macnote"), copyBtn = document.getElementById("macnote-copy");
var isPhone = /iPhone|iPod|iPad|Android/.test(notMac);
document.querySelectorAll('[data-download], a[href$="Veylit.dmg"]').forEach(function (a) {
  a.addEventListener("click", function (e) {
    var where = a.getAttribute("data-download") || "";
    if (!notMac || !note || !note.showModal) { track("Website.downloadClicked", where); return; }
    e.preventDefault();
    track("Website.downloadNotMac", where);
    document.getElementById("macnote-dev").textContent = notMac;
    copyBtn.textContent = "Copy the link";
    note.showModal();
  });
});
if (note) {
  var pageUrl = location.origin + location.pathname;
  document.getElementById("macnote-close").addEventListener("click", function () { note.close(); });
  // A click on the dimmed area around the card closes it
  note.addEventListener("click", function (e) {
    var r = note.getBoundingClientRect();
    if (e.target === note && (e.clientX < r.left || e.clientX > r.right || e.clientY < r.top || e.clientY > r.bottom)) note.close();
  });
  copyBtn.addEventListener("click", function () {
    if (isPhone && navigator.share) {
      navigator.share({ title: "Veylit for Mac", url: pageUrl }).catch(function () {});
      return;
    }
    var done = function () {
      copyBtn.textContent = "Copied";
      clearTimeout(copyBtn._t);
      copyBtn._t = setTimeout(function () { copyBtn.textContent = "Copy the link"; }, 1800);
    };
    var t = document.createElement("textarea"); t.value = pageUrl; t.setAttribute("readonly", "");
    t.style.position = "fixed"; t.style.top = "0"; t.style.opacity = "0";
    note.appendChild(t); t.select();
    var ok = false; try { ok = document.execCommand("copy"); } catch (err) {}
    t.remove();
    if (ok) done();
    else if (navigator.clipboard) navigator.clipboard.writeText(pageUrl).then(done).catch(function () {});
  });
}
document.querySelectorAll('a[href*="selar.com/showlove"]').forEach(function (a) {
  a.addEventListener("click", function () { track("Website.supportClicked"); });
});

// Copy the Homebrew command
document.querySelectorAll("[data-copy]").forEach(function (b) {
  b.addEventListener("click", function () {
    var text = b.getAttribute("data-copy");
    track("Website.brewCopied", b.getAttribute("data-where"));
    var done = function () {
      var label = b.querySelector("span"), icon = b.querySelector("use");
      b.classList.add("done"); label.textContent = "Copied"; icon.setAttribute("href", "#check");
      clearTimeout(b._t);
      b._t = setTimeout(function () { b.classList.remove("done"); label.textContent = "Copy"; icon.setAttribute("href", "#copy"); }, 1800);
    };
    // execCommand works in every browser inside a click; the async API is the backup.
    var t = document.createElement("textarea"); t.value = text; t.setAttribute("readonly", "");
    t.style.position = "fixed"; t.style.top = "0"; t.style.opacity = "0";
    document.body.appendChild(t); t.select(); t.setSelectionRange(0, text.length);
    var ok = false; try { ok = document.execCommand("copy"); } catch (e) {}
    t.remove();
    if (ok) done();
    else if (navigator.clipboard) navigator.clipboard.writeText(text).then(done, function () {});
  });
});

// Sound: videos autoplay muted (browsers require it); one tap turns sound on and
// starts that clip from the top. Only one video plays sound at a time.
var soundButtons = document.querySelectorAll(".sound");
function setSound(b, on) {
  var v = b.parentElement.querySelector("video");
  v.muted = !on;
  b.setAttribute("aria-pressed", on ? "true" : "false");
  b.setAttribute("aria-label", on ? "Turn sound off" : "Turn sound on");
  b.querySelector("span").textContent = on ? "Sound off" : "Sound on";
}
soundButtons.forEach(function (b) {
  b.addEventListener("click", function () {
    var v = b.parentElement.querySelector("video");
    var turnOn = v.muted;
    soundButtons.forEach(function (o) { if (o !== b) setSound(o, false); });
    setSound(b, turnOn);
    if (turnOn) { v.currentTime = 0; var p = v.play(); if (p) p.catch(function () {}); }
  });
});

// Nav hairline once scrolled
var nav = document.getElementById("nav");
addEventListener("scroll", function () { nav.classList.toggle("scrolled", scrollY > 8); }, {passive: true});

// Reveal on scroll
if ("IntersectionObserver" in window) {
  var io = new IntersectionObserver(function (entries) {
    entries.forEach(function (e) { if (e.isIntersecting) { e.target.classList.add("in"); io.unobserve(e.target); } });
  }, {rootMargin: "0px 0px -8% 0px", threshold: 0.08});
  document.querySelectorAll(".reveal").forEach(function (el, i) { el.style.transitionDelay = (el.classList.contains("feat") ? (i % 4) * 60 : 0) + "ms"; io.observe(el); });
} else {
  document.querySelectorAll(".reveal").forEach(function (el) { el.classList.add("in"); });
}

// Pause videos that are off screen (saves battery)
if ("IntersectionObserver" in window) {
  var vo = new IntersectionObserver(function (entries) {
    entries.forEach(function (e) { if (e.isIntersecting) { var p = e.target.play(); if (p) p.catch(function(){}); } else e.target.pause(); });
  }, {threshold: 0.1});
  document.querySelectorAll("video:not(#filmv)").forEach(function (v) { vo.observe(v); });
}

// Live star count from GitHub (fails quietly)
fetch("https://api.github.com/repos/code-savan/veylit").then(function (r) { return r.ok ? r.json() : null; }).then(function (d) {
  // Only show the count once it means something.
  if (d && typeof d.stargazers_count === "number" && d.stargazers_count >= 25) {
    var n = d.stargazers_count;
    var sc = document.getElementById("starcount"); if (sc) sc.textContent = "★ " + (n >= 1000 ? (n / 1000).toFixed(n >= 10000 ? 0 : 1) + "k" : n);
  }
}).catch(function () {});
// Notarization fund: support.json is updated by hand as support comes in
if (document.getElementById("fundbar")) fetch("/support.json", { cache: "no-store" }).then(function (r) { return r.ok ? r.json() : null; }).then(function (d) {
  if (!d || typeof d.raised !== "number") return;
  var goal = d.goal || 300, pct = Math.max(0, Math.min(100, d.raised / goal * 100));
  var bar = document.getElementById("fundbar"); if (bar) bar.style.width = pct + "%";
  var t = document.getElementById("fundraised"); if (t) t.textContent = "$" + Math.round(d.raised);
  var m = document.querySelector(".meter"); if (m) m.setAttribute("aria-valuenow", Math.round(d.raised));
}).catch(function () {});

// Everything below comes from release.js
(function () {
  var R = window.VEYLIT;
  if (!R) return;
  var still = matchMedia("(prefers-reduced-motion: reduce)").matches;
  var el = function (tag, cls, text) { var n = document.createElement(tag); if (cls) n.className = cls; if (text != null) n.textContent = text; return n; };

  // Version and size, wherever a page shows them
  document.querySelectorAll("[data-v]").forEach(function (n) { n.textContent = R[n.getAttribute("data-v")]; });

  // News line. Two copies make the loop; only the first is read out.
  var news = document.getElementById("news");
  if (news) {
    var line = function (hidden) {
      var set = el("div", "set");
      if (hidden) set.setAttribute("aria-hidden", "true");
      R.news.forEach(function (n) {
        var item = el(n.show ? "button" : "span", "item");
        if (n.show) { item.type = "button"; item.setAttribute("data-show", n.show); if (hidden) item.tabIndex = -1; }
        var emo = el("span", "emo", n.emoji); emo.setAttribute("aria-hidden", "true"); item.appendChild(emo);
        n.text.split("*").forEach(function (part, i) { if (part) item.appendChild(i % 2 ? el("em", "", part) : document.createTextNode(part)); });
        set.appendChild(item);
      });
      return set;
    };
    var track_ = el("div", "track");
    track_.append(line(false), line(true));
    news.appendChild(track_);
    track_.style.setProperty("--t", Math.round(track_.scrollWidth / 2 / 55) + "s"); // 55 px a second
  }

  // The feature card
  var card, video, at = 0, picked = false;
  function build() {
    card = el("dialog", "tour"); card.setAttribute("aria-labelledby", "tour-h");
    card.innerHTML = '<div class="top"><h2 id="tour-h"></h2><a target="_blank" rel="noopener">Release notes</a>' +
      '<button class="x" type="button" aria-label="Close"><svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.6" stroke-linecap="round"><path d="M5 5l14 14M19 5 5 19"/></svg></button></div>' +
      '<div class="body"><div class="tabs" role="tablist" aria-label="Features"></div><div class="panel" role="tabpanel" id="tour-p"><video muted playsinline preload="none"></video><div class="say"><h3></h3><p></p></div></div></div>';
    card.querySelector("h2").textContent = "Everything in Veylit " + R.version;
    card.querySelector("a").href = R.notes;
    var tabs = card.querySelector(".tabs");
    R.features.forEach(function (f, i) {
      var b = el("button", "", f.name); b.type = "button"; b.setAttribute("role", "tab"); b.setAttribute("aria-controls", "tour-p"); b.id = "tour-t" + i;
      if (f.fresh) b.appendChild(el("i", "", "New"));
      b.addEventListener("click", function () { picked = true; go(i); });
      tabs.appendChild(b);
    });
    tabs.addEventListener("keydown", function (e) {
      var d = { ArrowDown: 1, ArrowRight: 1, ArrowUp: -1, ArrowLeft: -1 }[e.key];
      if (!d) return;
      e.preventDefault(); picked = true; go(at + d); tabs.children[at].focus();
    });
    video = card.querySelector("video");
    if (still) video.controls = true;
    // Plays through every feature, until you choose one. Then that one repeats.
    video.addEventListener("ended", function () { if (picked) { video.currentTime = 0; video.play(); } else go(at + 1); });
    card.querySelector(".x").addEventListener("click", function () { card.close(); });
    card.addEventListener("click", function (e) { if (e.target === card) card.close(); });
    card.addEventListener("close", function () { video.pause(); });
    document.body.appendChild(card);
  }
  function go(i) {
    var n = R.features.length; at = (i + n) % n;
    var f = R.features[at], src = "/media/features/" + f.id;
    card.querySelectorAll("[role=tab]").forEach(function (b, k) { b.setAttribute("aria-selected", k === at); b.tabIndex = k === at ? 0 : -1; });
    card.querySelector("#tour-p").setAttribute("aria-labelledby", "tour-t" + at);
    var tab = card.querySelectorAll("[role=tab]")[at], row = tab.parentElement;
    if (row.scrollWidth > row.clientWidth) row.scrollTo({ left: tab.offsetLeft - row.offsetLeft - 40, behavior: still ? "auto" : "smooth" });
    video.poster = src + ".jpg"; video.src = src + ".mp4"; video.setAttribute("aria-label", f.title);
    if (!still) { var p = video.play(); if (p) p.catch(function () {}); }
    var h = card.querySelector(".say h3"); h.textContent = f.title;
    if (f.keys) h.appendChild(el("kbd", "", f.keys));
    card.querySelector(".say p").textContent = f.text;
  }
  function show(id, where) {
    if (!card) build();
    if (!card.showModal) return;
    var i = R.features.findIndex(function (f) { return f.id === id; });
    picked = i >= 0;
    soundButtons.forEach(function (b) { setSound(b, false); });
    card.showModal(); go(Math.max(i, 0));
    card.querySelectorAll("[role=tab]")[at].focus({ preventScroll: true });
    track("Website.featuresOpened", where || id || "version");
  }
  document.addEventListener("click", function (e) {
    var b = e.target.closest && e.target.closest("[data-show]");
    if (b) show(b.getAttribute("data-show"));
  });
  if (location.hash === "#new") show("", "link");

  // The film: nothing loads until it's asked for
  var film = document.getElementById("filmv");
  if (film) {
    var box = film.closest(".film");
    var start = function () {
      if (box.classList.contains("playing")) return;
      box.classList.add("playing"); film.controls = true;
      soundButtons.forEach(function (b) { setSound(b, false); });
      var p = film.play(); if (p) p.catch(function () {});
      film.focus({ preventScroll: true });
      track("Website.filmPlayed");
    };
    box.querySelector(".bigplay").addEventListener("click", start);
    film.addEventListener("click", start);
    film.addEventListener("ended", function () { box.classList.remove("playing"); film.controls = false; film.load(); });
    if ("IntersectionObserver" in window) new IntersectionObserver(function (e) { if (!e[0].isIntersecting) film.pause(); }).observe(film);
  }
})();
