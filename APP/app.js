(() => {
  "use strict";

  const $ = (s, el = document) => el.querySelector(s);
  const esc = s => String(s ?? "").replace(/[&<>"']/g, c => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]));

  // ---------- Stato ----------
  const cache = new Map();           // id -> item normalizzato
  const store = {
    get(k, d) { try { return JSON.parse(localStorage.getItem(k)) ?? d; } catch { return d; } },
    set(k, v) { try { localStorage.setItem(k, JSON.stringify(v)); } catch {} },
  };
  let myList = store.get("scomm.list", []);   // array di item normalizzati
  const inList = id => myList.some(x => x.id === id);

  let view = "home";
  let query = "";
  let sort = "Data di uscita";
  let genere = "";
  let anno = "";
  let mode = "";                              // "tv" | "pc" — chiesto a ogni avvio
  let tipo = store.get("scomm.type", "Film"); // "Film" | "Serie TV"

  let exploreOffset = 0, exploreCount = null, exploreDone = false, exploreLoading = false;
  let reqToken = 0;
  let heroItem = null;
  let modalId = null;
  let currentItem = null;

  // ---------- Formatter ----------
  const fmtDur = min => {
    if (!min) return "";
    if (min < 60) return `${min} min`;
    const h = Math.floor(min / 60), m = min % 60;
    return m ? `${h}h ${m}m` : `${h}h`;
  };
  const kindLabel = it => {
    if (it.kind === "series") return it.season ? `S${it.season} · E${it.episode ?? "?"}` : "Serie TV";
    return "Film";
  };
  const metaText = it => [it.year, it.rating ? "★ " + it.rating : null, kindLabel(it), it.durationMin ? fmtDur(it.durationMin) : null]
    .filter(Boolean).join("  ·  ");

  // ---------- Loading ----------
  const showLoading = () => { $("#loading").hidden = false; };
  const hideLoading = () => { $("#loading").hidden = true; };

  // ---------- Stato (URL + adblock + indicatori) ----------
  function setDot(el, ok) {
    el.classList.toggle("ok", !!ok);
    el.classList.toggle("bad", !ok);
  }

  let domainReady = null;
  function ensureDomain() {
    if (domainReady) return domainReady;
    domainReady = refreshStatus();
    return domainReady;
  }

  async function refreshStatus() {
    try {
      const r = await fetch("/domain");
      const d = await r.json();
      if (d && d.current) {
        MovieX.site = "https://" + d.current;
        const foot = $("#domainFoot");
        if (foot) foot.textContent = "Dominio: " + d.current + (d.version ? "  ·  MovieX " + d.version : "");
      }
      setDot($("#dotDomain"), !!(d && d.ok));
    } catch (e) { setDot($("#dotDomain"), false); }

    try {
      const r = await fetch("/adblock/status");
      const a = await r.json();
      setDot($("#dotAdblock"), !!(a && a.ok));
    } catch (e) { setDot($("#dotAdblock"), false); }
  }

  // ---------- Card ----------
  function card(it) {
    const el = document.createElement("div");
    el.className = "card";
    el.tabIndex = 0;
    el.dataset.id = it.id;
    const poster = it.tileUrl || it.posterUrl;
    el.innerHTML = `
      ${poster ? `<img src="${esc(poster)}" alt="" loading="lazy" onerror="this.style.opacity=0">` : `<div class="card-ph"></div>`}
      <span class="card-kind">${esc(kindLabel(it))}</span>
      <button class="card-add ${inList(it.id) ? "on" : ""}" aria-label="Aggiungi alla mia lista" title="La mia lista">${inList(it.id) ? "✓" : "+"}</button>
      <div class="card-info">
        <span class="card-title">${esc(it.title)}</span>
        <span class="card-meta">${esc([it.year, it.rating ? "★ " + it.rating : null].filter(Boolean).join(" · "))}</span>
      </div>
      <span class="q-badge" hidden></span>`;
    el.addEventListener("click", e => {
      if (e.target.closest(".card-add")) { toggleList(it); return; }
      openModal(it);
    });
    el.addEventListener("keydown", e => {
      if (e.key === "Enter" || e.key === " ") { e.preventDefault(); openModal(it); }
    });
    if (it.slug) {
      el.dataset.qkey = it.id + ":" + it.slug;
      qualityObserver.observe(el);
    }
    return el;
  }

  // ---------- Risoluzione (lazy, via /quality) ----------
  const qualityCache = new Map();
  const qualityPending = new Map();
  let qualityTimer = null;

  function requestQualityKey(key, id) {
    if (qualityCache.has(id)) return;
    if (qualityPending.has(key)) return;
    qualityPending.set(key, id);
    if (!qualityTimer) qualityTimer = setTimeout(flushQuality, 300);
  }

  async function flushQuality() {
    qualityTimer = null;
    if (!qualityPending.size) return;
    const keys = [...qualityPending.keys()].slice(0, 6);
    keys.forEach(k => qualityPending.delete(k));
    try {
      const res = await fetch("/quality?ids=" + encodeURIComponent(keys.join(",")));
      const data = await res.json();
      for (const id of Object.keys(data || {})) {
        const q = data[id];
        if (!q) continue;
        qualityCache.set(Number(id), q);
        document.querySelectorAll(`.card[data-id="${id}"] .q-badge`).forEach(b => { b.textContent = q; b.hidden = false; });
      }
    } catch (e) {}
    if (qualityPending.size) qualityTimer = setTimeout(flushQuality, 500);
  }

  const qualityObserver = new IntersectionObserver(entries => {
    entries.forEach(en => {
      if (en.isIntersecting) {
        qualityObserver.unobserve(en.target);
        requestQualityKey(en.target.dataset.qkey, Number(en.target.dataset.id));
      }
    });
  }, { rootMargin: "700px" });

  // ---------- Righe ----------
  function row(title, items) {
    const sec = document.createElement("section");
    sec.className = "row";
    sec.innerHTML = `<h2>${esc(title)}</h2>
      <div class="track-wrap">
        <button class="arrow prev" aria-label="Indietro" hidden>‹</button>
        <div class="track"></div>
        <button class="arrow next" aria-label="Avanti" hidden>›</button>
      </div>`;
    const track = $(".track", sec), prev = $(".prev", sec), next = $(".next", sec);
    items.forEach(v => track.appendChild(card(v)));
    const sync = () => {
      prev.hidden = track.scrollLeft < 8;
      next.hidden = track.scrollLeft + track.clientWidth >= track.scrollWidth - 8;
    };
    track.addEventListener("scroll", sync, { passive: true });
    prev.onclick = () => track.scrollBy({ left: -track.clientWidth * 0.85, behavior: "smooth" });
    next.onclick = () => track.scrollBy({ left: track.clientWidth * 0.85, behavior: "smooth" });
    requestAnimationFrame(sync);
    return sec;
  }

  function gridEl() { const d = document.createElement("div"); d.className = "grid"; return d; }

  // ---------- Hero ----------
  function renderHero(items) {
    const hero = $("#hero");
    const pool = items.filter(Boolean);
    if (view !== "home" || query || !pool.length) { hero.hidden = true; return; }
    if (!heroItem) heroItem = pool[0];
    const v = heroItem;
    hero.hidden = false;
    hero.innerHTML = `
      <div class="hero-media"><img src="${esc(v.backdropUrl || v.tileUrl || v.posterUrl)}" alt=""></div>
      <div class="hero-content">
        <div class="hero-tag">${esc(kindLabel(v))} · ${esc(v.genres[0] || "")}</div>
        <h1>${esc(v.title)}</h1>
        <p>${esc(v.plot)}</p>
        <div class="hero-actions">
          <button class="btn" id="heroPlay">▶ Guarda</button>
          <button class="btn ghost" id="heroInfo">Dettagli</button>
        </div>
      </div>`;
    $("#heroPlay").onclick = () => openModal(v);
    $("#heroInfo").onclick = () => openModal(v);
  }

  // ---------- Home ----------
  async function loadHome() {
    showLoading();
    const token = ++reqToken;
    try {
      const [latest, rated, viewed] = await Promise.all([
        MovieX.fetchArchive({ tipo, sort: "Data di uscita", limit: 40 }),
        MovieX.fetchArchive({ tipo, sort: "Valutazione", limit: 30 }),
        MovieX.fetchArchive({ tipo, sort: "Views", limit: 30 }),
      ]);
      const genres = await Promise.all(MovieX.homeGenres.map(g =>
        MovieX.fetchArchive({ tipo, genere: g, sort: "Data di uscita", limit: 30 })));
      if (token !== reqToken) return;

      const L = (latest.items || []).map(MovieX.normalize);
      const R = (rated.items || []).map(MovieX.normalize);
      const V = (viewed.items || []).map(MovieX.normalize);
      [...L, ...R, ...V, ...genres.flatMap(g => (g.items || []).map(MovieX.normalize))]
        .forEach(it => cache.set(it.id, it));

      const rows = $("#rows");
      rows.innerHTML = "";
      renderHero(L);
      document.body.classList.toggle("plain", $("#hero").hidden);

      if (L.length) rows.appendChild(row("Nuove uscite", L));
      if (V.length) rows.appendChild(row("Più visti", V));
      if (R.length) rows.appendChild(row("Più votati", R));
      genres.forEach((g, i) => {
        const items = (g.items || []).map(MovieX.normalize);
        if (items.length) rows.appendChild(row(MovieX.homeGenres[i], items));
      });
    } catch (e) {
      if (token === reqToken) showError("Impossibile caricare il catalogo. Riavvia serve.ps1 e riprova.");
    } finally {
      if (token === reqToken) hideLoading();
    }
  }

  // ---------- Esplora ----------
  function populateFilters() {
    const sortSel = $("#fSort");
    sortSel.innerHTML = MovieX.sorts.map(s => `<option value="${esc(s.value)}" ${s.value === sort ? "selected" : ""}>${esc(s.label)}</option>`).join("");

    const genSel = $("#fGenere");
    genSel.innerHTML = `<option value="">Tutti</option>` + MovieX.generi.map(g => `<option value="${esc(g)}" ${g === genere ? "selected" : ""}>${esc(g)}</option>`).join("");

    const annoSel = $("#fAnno");
    annoSel.innerHTML = `<option value="">Tutti</option>` + MovieX.anni.map(a => `<option value="${a}" ${a === anno ? "selected" : ""}>${a}</option>`).join("");
  }

  function syncTipoUI() {
    document.querySelectorAll("#typeToggle .tt-btn").forEach(b => b.classList.toggle("on", b.dataset.type === tipo));
  }

  async function loadExplore(reset = false) {
    if (reset) { exploreOffset = 0; exploreDone = false; $("#exploreGrid").innerHTML = ""; }
    if (exploreLoading || exploreDone) return;
    exploreLoading = true;
    showLoading();
    const token = ++reqToken;
    try {
      const data = await MovieX.fetchArchive({ q: "", sort, tipo, genere, anno, offset: exploreOffset, limit: 60 });
      const items = (data.items || []).map(MovieX.normalize);
      items.forEach(it => cache.set(it.id, it));
      if (token !== reqToken) return;
      exploreCount = data.count ?? null;
      exploreOffset += items.length;
      if (items.length < 60) exploreDone = true;
      appendExplore(items);
      $("#exploreCount").textContent = exploreCount != null ? `${exploreCount.toLocaleString("it-IT")} titoli` : "";
      if (!items.length && exploreOffset === 0) showError("Nessun risultato con questi filtri.");
    } catch (e) {
      if (token === reqToken) showError("Errore nel caricamento. Riprova.");
    } finally {
      if (token === reqToken) { exploreLoading = false; hideLoading(); }
    }
  }

  function appendExplore(items) {
    const grid = $("#exploreGrid");
    const frag = document.createDocumentFragment();
    items.forEach(it => frag.appendChild(card(it)));
    grid.appendChild(frag);
  }

  // ---------- Ricerca ----------
  async function search(q) {
    showLoading();
    const token = ++reqToken;
    try {
      const data = await MovieX.fetchArchive({ q, tipo, limit: 60 });
      const items = (data.items || []).map(MovieX.normalize);
      items.forEach(it => cache.set(it.id, it));
      if (token !== reqToken) return;
      const rows = $("#rows");
      rows.innerHTML = "";
      $("#hero").hidden = true;
      document.body.classList.add("plain");
      if (!items.length) { showError(`Nessun risultato per “${q}”.`); return; }
      const grid = gridEl();
      const sec = document.createElement("section");
      sec.className = "row";
      sec.innerHTML = `<h2>Risultati per “${esc(q)}”</h2>`;
      items.forEach(it => grid.appendChild(card(it)));
      sec.appendChild(grid);
      rows.appendChild(sec);
      if (data.count > items.length) {
        const note = document.createElement("p");
        note.className = "empty-note";
        note.textContent = `Mostrati i primi ${items.length} di ${data.count.toLocaleString("it-IT")} risultati — affina la ricerca.`;
        rows.appendChild(note);
      }
    } catch (e) {
      if (token === reqToken) showError("Ricerca non riuscita. Riprova.");
    } finally {
      if (token === reqToken) hideLoading();
    }
  }

  // ---------- La mia lista ----------
  function renderList() {
    const rows = $("#rows");
    rows.innerHTML = "";
    $("#hero").hidden = true;
    document.body.classList.add("plain");
    if (!myList.length) { showError("La tua lista è vuota. Premi + su un titolo per aggiungerlo."); return; }
    const grid = gridEl();
    const sec = document.createElement("section");
    sec.className = "row";
    sec.innerHTML = `<h2>La mia lista</h2>`;
    myList.forEach(it => grid.appendChild(card(it)));
    sec.appendChild(grid);
    rows.appendChild(sec);
  }

  function toggleList(it) {
    myList = inList(it.id) ? myList.filter(x => x.id !== it.id) : [it, ...myList];
    store.set("scomm.list", myList);
    updateListBtn(it.id);
    document.querySelectorAll(`.card[data-id="${it.id}"] .card-add`).forEach(b => {
      b.classList.toggle("on", inList(it.id));
      b.textContent = inList(it.id) ? "✓" : "+";
    });
    if (view === "list") renderList();
  }
  function updateListBtn(id) {
    $("#mListBtn").textContent = inList(id) ? "✓ Nella mia lista" : "+ La mia lista";
  }

  // ---------- Modal / dettaglio ----------
  function openModal(it) {
    modalId = it.id;
    currentItem = it;
    $("#mBackdrop").src = it.backdropUrl || it.tileUrl || it.posterUrl || "";
    $("#mBackdrop").style.display = it.backdropUrl || it.tileUrl ? "" : "none";
    $("#mTitle").textContent = it.title;
    $("#mMeta").textContent = metaText(it);
    $("#mDesc").textContent = it.plot || "";
    $("#mDesc").classList.toggle("na", !it.plot);
    $("#mGenres").innerHTML = it.genres.map(g => `<span class="g-chip">${esc(g)}</span>`).join("");
    const poster = $("#mPoster");
    poster.innerHTML = it.posterUrl ? `<img src="${esc(it.posterUrl)}" alt="">` : "";
    $("#mCast").innerHTML = "";
    $("#mCrew").innerHTML = "";
    $("#mExtra").innerHTML = "";
    const url = MovieX.titleUrl(it);
    $("#mOpen").href = url;
    $("#mListBtn").dataset.id = it.id;
    updateListBtn(it.id);
    const modal = $("#modal");
    modal.hidden = false;
    modal.scrollTop = 0;
    document.body.classList.add("lock");

    loadDetail(it);
  }

  async function loadDetail(it) {
    try {
      const res = await fetch(`/detail?id=${encodeURIComponent(it.id)}&slug=${encodeURIComponent(it.slug)}`);
      if (!res.ok) return;
      const d = await res.json();
      if (!d || d.ok === false || it.id !== modalId) return;

      if (d.plot) {
        $("#mDesc").textContent = d.plot;
        $("#mDesc").classList.remove("na");
      } else if (!it.plot) {
        $("#mDesc").textContent = "Trama non disponibile per questo titolo.";
        $("#mDesc").classList.add("na");
      }
      if (d.cast && d.cast.length) {
        $("#mCast").innerHTML = `<h3>Cast</h3><div class="cast-list">` +
          d.cast.map(c => `<span class="cast-item">${esc(c)}</span>`).join("") + `</div>`;
      }
      const crew = [];
      if (d.director) crew.push(`Regia: ${d.director}`);
      if (d.creators && d.creators.length) crew.push(`Creata da: ${d.creators.join(", ")}`);
      if (crew.length) $("#mCrew").innerHTML = crew.map(c => `<div class="crew-line">${esc(c)}</div>`).join("");

      const extra = [];
      if (d.quality) extra.push(`Risoluzione: ${d.quality}`);
      if (d.releaseDate) extra.push(`Uscita: ${d.releaseDate}`);
      if (d.networks && d.networks.length) extra.push(d.networks.join(", "));
      if (extra.length) $("#mExtra").innerHTML = extra.map(e => `<div>${esc(e)}</div>`).join("");
    } catch (e) { /* dettaglio opzionale */ }
  }

  function closeModal() {
    const modal = $("#modal");
    if (modal.hidden) return;
    modal.hidden = true;
    document.body.classList.remove("lock");
    modalId = null;
    currentItem = null;
  }

  // ---------- Rendering principale ----------
  function showError(msg) {
    const empty = $("#empty");
    empty.textContent = msg;
    empty.hidden = false;
  }
  function clearError() { $("#empty").hidden = true; }

  function render() {
    const rows = $("#rows"), explore = $("#explore");
    rows.innerHTML = "";
    explore.hidden = true;
    clearError();
    document.body.classList.remove("plain");

    const q = query.trim();
    if (q.length >= 3) { search(q); return; }

    if (view === "explore") {
      $("#hero").hidden = true;
      document.body.classList.add("plain");
      explore.hidden = false;
      if (!$("#exploreGrid").childElementCount) loadExplore(true);
      return;
    }
    if (view === "list") { renderList(); return; }

    loadHome();
  }

  // ---------- Setup iniziale (TV/PC) ----------
  function applyMode() {
    document.body.classList.toggle("tv", mode === "tv");
  }
  function openSetup() {
    $("#setup").hidden = false;
    document.body.classList.add("lock");
  }
  function closeSetup() {
    $("#setup").hidden = true;
    document.body.classList.remove("lock");
  }
  async function startApp() {
    applyMode();
    populateFilters();
    syncTipoUI();
    await ensureDomain();
    render();
  }

  document.querySelectorAll(".setup-card[data-mode]").forEach(b => b.addEventListener("click", () => {
    mode = b.dataset.mode;
    closeSetup();
    startApp();
  }));
  $("#setupBtn").addEventListener("click", openSetup);

  // ---------- Eventi UI ----------
  document.addEventListener("click", e => {
    if (e.target.closest("[data-close]")) closeModal();
  });
  $("#mListBtn").onclick = () => {
    const id = Number($("#mListBtn").dataset.id);
    const it = cache.get(id);
    if (it) toggleList(it);
  };
  $("#mWatch").onclick = () => {
    if (!currentItem) return;
    window.location.href = MovieX.titleUrl(currentItem) + "/watching";
  };

  document.querySelectorAll("[data-view]").forEach(b => b.addEventListener("click", e => {
    e.preventDefault();
    view = b.dataset.view;
    query = ""; $("#searchInput").value = "";
    document.querySelectorAll(".nav-link").forEach(n => n.classList.toggle("active", n.dataset.view === view));
    scrollTo({ top: 0 });
    render();
  }));

  const searchBox = $("#search"), input = $("#searchInput");
  $("#searchBtn").onclick = () => {
    searchBox.classList.toggle("open");
    if (searchBox.classList.contains("open")) input.focus(); else { input.value = ""; query = ""; render(); }
  };
  let searchTimer;
  input.addEventListener("input", () => {
    query = input.value;
    clearTimeout(searchTimer);
    searchTimer = setTimeout(() => {
      view = "home";
      document.querySelectorAll(".nav-link").forEach(n => n.classList.toggle("active", n.dataset.view === "home"));
      render();
    }, 300);
  });
  input.addEventListener("blur", () => { if (!input.value) searchBox.classList.remove("open"); });

  document.addEventListener("keydown", e => {
    if (e.key === "Escape") {
      if (!$("#modal").hidden) closeModal();
      else if (!$("#setup").hidden) closeSetup();
      else if (searchBox.classList.contains("open") && !query) searchBox.classList.remove("open");
    }
  });

  addEventListener("scroll", () => $("#nav").classList.toggle("solid", scrollY > 40), { passive: true });

  // Filtri esplora
  $("#fSort").addEventListener("change", e => { sort = e.target.value; loadExplore(true); });
  $("#fGenere").addEventListener("change", e => { genere = e.target.value; loadExplore(true); });
  $("#fAnno").addEventListener("change", e => { anno = e.target.value; loadExplore(true); });

  // Toggle Film / Serie TV (in alto)
  function setTipo(t) {
    if (tipo === t) return;
    tipo = t;
    store.set("scomm.type", tipo);
    syncTipoUI();
    heroItem = null;
    exploreOffset = 0; exploreDone = false; $("#exploreGrid").innerHTML = "";
    render();
  }
  $("#typeToggle").addEventListener("click", e => {
    const btn = e.target.closest(".tt-btn");
    if (btn) setTipo(btn.dataset.type);
  });

  // Scroll infinito esplora
  const sentinelObs = new IntersectionObserver(entries => {
    if (entries.some(en => en.isIntersecting) && view === "explore") loadExplore(false);
  }, { rootMargin: "800px" });
  sentinelObs.observe($("#exploreSentinel"));

  // ---------- Avvio ----------
  populateFilters();
  applyMode();
  syncTipoUI();
  (async function init() {
    await ensureDomain();
    if (!mode) {
      openSetup();
    } else {
      render();
    }
  })();
  setInterval(refreshStatus, 60000);
})();
