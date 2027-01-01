/*
  CONFIG + CLIENT API MovieX
  -------------------------
  I dati arrivano dall'API pubblica di streaming-community.promo tramite il
  proxy locale (/api/* -> https://streaming-community.promo/*). Niente CORS,
  tutto gestito da serve.ps1.
*/

window.MovieX = {
  site: "https://streaming-community.democrat",
  img: "https://img.streaming-community.democrat",

  // Opzioni "ordina per" -> valore accettato dall'API (sort=...)
  sorts: [
    { value: "Data di uscita",      label: "Data di uscita" },
    { value: "Momento",             label: "Momento" },
    { value: "Data di aggiornamento", label: "Aggiornati di recente" },
    { value: "Data di aggiunta",    label: "Aggiunti di recente" },
    { value: "Valutazione",         label: "Valutazione" },
    { value: "Views",               label: "Più visti" },
    { value: "Nome",                label: "Titolo (A-Z)" },
  ],

  tipo: [
    { value: "",        label: "Tutti" },
    { value: "Film",    label: "Film" },
    { value: "Serie TV", label: "Serie TV" },
  ],

  generi: [
    "Azione", "Animazione", "Avventura", "Commedia", "Crime", "Documentario",
    "Dramma", "Famiglia", "Fantascienza", "Fantasy", "Guerra", "Horror",
    "Mistero", "Musica", "Romance", "Storia", "Thriller", "Western",
  ],

  anni: [
    "2026", "2025", "2024", "2023", "2022", "2021", "2020", "2019", "2018",
    "2017", "2016", "2015", "2014", "2013", "2012", "2011", "2010", "2009",
    "2008", "2007", "2006", "2005", "2004", "2003", "2002", "2001", "2000",
    "1990", "1980", "1970", "1960", "1950", "1940", "1930",
  ],

  // Righe del tema "generi" sulla home
  homeGenres: ["Animazione", "Azione", "Commedia", "Fantascienza", "Thriller", "Dramma"],
};

// Client per l'API archive. Restituisce { ok, count, items }
window.MovieX.fetchArchive = async function (params = {}) {
  const qs = new URLSearchParams();
  for (const [k, v] of Object.entries(params)) {
    if (v !== "" && v !== null && v !== undefined) qs.set(k, String(v));
  }
  qs.set("count", "1");
  const res = await fetch("/api/v1/web/archive?" + qs.toString());
  if (!res.ok) throw new Error("HTTP " + res.status);
  const data = await res.json();
  if (data && !data.ok && data.items === undefined) throw new Error("API error");
  return data;
};

// URL della scheda ufficiale (dove si guarda il titolo)
window.MovieX.titleUrl = function (item) {
  return `${window.MovieX.site}/titles/${item.id}-${item.slug}-streaming`;
};

// Normalizza un item dell'API in una forma comoda da usare.
window.MovieX.normalize = function (raw) {
  return {
    id: raw.id,
    title: raw.title || "",
    slug: raw.slug || String(raw.id),
    kind: raw.kind || "movie",            // "movie" | "series"
    year: raw.year || null,
    rating: raw.rating ? Number(raw.rating) : null,
    durationMin: raw.durationMin || null,
    genres: raw.genres || [],
    plot: raw.plot || "",
    posterUrl: raw.posterUrl || null,
    tileUrl: raw.tileUrl || raw.posterUrl || null,
    backdropUrl: raw.backdropUrl || raw.cleanUrl || raw.tileUrl || null,
    logoUrl: raw.logoUrl || null,
    season: raw.season || null,
    episode: raw.episode || null,
    imdbId: raw.imdbId || null,
  };
};
