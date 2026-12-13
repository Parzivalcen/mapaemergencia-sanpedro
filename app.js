(() => {
"use strict";
const C = window.CONFIG || {};
const MIN = C.MIN_REPORTES || 3;
const OPS = C.OPERADORAS || ["Tigo", "Personal", "Claro"];
const OPC = C.OPERADORA_COLOR || {};
const ARBOL_ON = C.PREGUNTA_ARBOL !== false;
const FOTO_ON = ARBOL_ON && C.FOTOS_ARBOL === true;
const UBIC_ON = ARBOL_ON && C.UBICACION_ARBOL === true;
const RCOLS = "device_id,lat,lng,barrio_id,luz,agua,senal,senal_nivel,operadora,sin_luz_desde,recorte," + (ARBOL_ON ? "arbol," : "") + (FOTO_ON ? "foto," : "") + (UBIC_ON ? "arbol_lat,arbol_lng," : "") + "created_at";
// árbol caído: 0 no hay · 1 en la vereda · 2 ocupa un carril · 3 corta todo el paso · 4 sobre cables
const ARB = ["No hay", "En la vereda", "Ocupa un carril", "Corta todo el paso", "Sobre cables"];
const ARB_COL = ["#9aa3ad", "#1f9d55", "#f0b400", "#d7263d", "#d7263d"];
const opDot = (o) => `<i class="od" style="background:${OPC[o] || "#888"}"></i>`;
const DEMO = !(C.SUPABASE_URL && C.SUPABASE_ANON_KEY);
// Ciudad del mapa: sale de ciudades.js (este fork cubre una sola ciudad).
const CIUDAD = (window.CIUDADES && window.CIUDADES.features[0] && window.CIUDADES.features[0].properties.nombre) || "San Pedro de Ycuamandyyú";
// Nombre del sitio para los textos que se comparten (sale de SITIO_URL, así al cambiar
// de dominio no queda hardcodeado el viejo).
const SITIO_TXT = (() => { try { return new URL(C.SITIO_URL || location.href).host.replace(/^www\./, ""); } catch { return CIUDAD; } })();
// El área del mapa la definen los barrios de barrios.js (ver barrios.js / config.js).

const COL = { ok: "#1f9d55", mid: "#f0b400", bad: "#d7263d", nd: "#9aa3ad" };
const $ = (s) => document.querySelector(s);
const $$ = (s) => [...document.querySelectorAll(s)];
const esc = (s) => String(s ?? "").replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]));
const pct = (x) => Math.round(x * 100) + "%";
const lvl = (r) => (r.senal_nivel != null ? r.senal_nivel : r.senal ? 2 : 0); // 0 sin · 1 va y viene · 2 buena
const LVL = ["sin señal", "va y viene", "buena"];
// Sin fecha de corte general: cada vecino indica desde cuándo está sin luz, con el
// calendario del formulario. Queda la marca de "volvió y se cortó otra vez".
const DESDE = [
  { k: "recorte", t: "Volvió y se cortó otra vez" }
];
// "2026-12-10" -> ISO a mediodía local, así el cambio de día por zona horaria no corre la fecha
function fechaLocalIso(v) {
  const m = /^(\d{4})-(\d{2})-(\d{2})$/.exec(v || "");
  return m ? new Date(+m[1], +m[2] - 1, +m[3], 12, 0, 0).toISOString() : null;
}
// ISO -> "2026-12-10" en hora local, para precargar el calendario
const isoDia = (iso) => { const d = new Date(iso), p = (n) => String(n).padStart(2, "0"); return `${d.getFullYear()}-${p(d.getMonth() + 1)}-${p(d.getDate())}`; };
const hoursSince = (iso) => (Date.now() - new Date(iso).getTime()) / 3.6e6;
const ls = {
  get(k, d) { try { const v = localStorage.getItem(k); return v == null ? d : JSON.parse(v); } catch { return d; } },
  set(k, v) { try { localStorage.setItem(k, JSON.stringify(v)); return true; } catch { return false; } }
};
function ago(iso) {
  const m = Math.max(0, Math.round((Date.now() - new Date(iso).getTime()) / 60000));
  if (m < 1) return "recién";
  if (m < 60) return "hace " + m + " min";
  const h = Math.floor(m / 60);
  return "hace " + h + " h" + (m % 60 && h < 6 ? " " + (m % 60) + " min" : "");
}

/* ---------- identidad del dispositivo (anónima) ---------- */
let deviceId = ls.get("sb_device", null);
const PRIMERA_VISITA = !deviceId;
if (!deviceId) {
  deviceId = (crypto.randomUUID ? crypto.randomUUID() : Date.now().toString(36) + Math.random().toString(36).slice(2));
  ls.set("sb_device", deviceId);
}

/* ---------- barrios + punto en polígono ---------- */
const FEATS = (window.BARRIOS && window.BARRIOS.features) || [];
const BY_ID = {};
for (const f of FEATS) {
  const polys = f.geometry.type === "Polygon" ? [f.geometry.coordinates] : f.geometry.coordinates;
  let w = 180, e = -180, s = 90, n = -90;
  for (const p of polys) for (const ring of p) for (const [x, y] of ring) { if (x < w) w = x; if (x > e) e = x; if (y < s) s = y; if (y > n) n = y; }
  f._polys = polys; f._bb = [w, s, e, n];
  BY_ID[f.properties.id] = f;
}
// "San Vicente · Lambaré" (la ciudad principal del mapa va sin sufijo)
const nomB = (f) => f ? f.properties.nombre + (f.properties.ciudad && f.properties.ciudad !== CIUDAD ? " · " + f.properties.ciudad : "") : "";
function inRing(x, y, r) {
  let inside = false;
  for (let i = 0, j = r.length - 1; i < r.length; j = i++) {
    const [xi, yi] = r[i], [xj, yj] = r[j];
    if ((yi > y) !== (yj > y) && x < ((xj - xi) * (y - yi)) / (yj - yi) + xi) inside = !inside;
  }
  return inside;
}
// índice por zonas de ~1 km: cada punto solo se prueba contra los barrios cercanos
const GRID = {}, GK = (x, y) => Math.floor(x * 100) + "," + Math.floor(y * 100);
for (const f of FEATS) {
  const [w, s, e, n] = f._bb;
  for (let x = Math.floor(w * 100); x <= Math.floor(e * 100); x++)
    for (let y = Math.floor(s * 100); y <= Math.floor(n * 100); y++) (GRID[x + "," + y] || (GRID[x + "," + y] = [])).push(f);
}
function barrioAt(lat, lng) {
  let fondo = null;   // zona local dibujada a mano: solo cuenta si no cae en un barrio
  for (const f of GRID[GK(lng, lat)] || []) {
    const [w, s, e, n] = f._bb;
    if (lng < w || lng > e || lat < s || lat > n) continue;
    for (const p of f._polys) {
      if (inRing(lng, lat, p[0]) && !p.slice(1).some((h) => inRing(lng, lat, h))) {
        if (f.properties.fondo) { if (!fondo) fondo = f; break; }
        return f;
      }
    }
  }
  return fondo;
}

/* ---------- zona permitida: los barrios + un margen alrededor ---------- */
// Los reportes solo se aceptan dentro de los barrios del mapa o a menos de
// MARGEN_REPORTE_M metros de su borde. Un punto en ese margen se asigna al barrio
// más cercano, para que no quede huérfano.
const MARGEN_M = Number(C.MARGEN_REPORTE_M) > 0 ? Number(C.MARGEN_REPORTE_M) : 300;
const _CLAT = (window.CIUDADES && window.CIUDADES.features[0] && window.CIUDADES.features[0].properties.lat) || -24.09;
const M_LAT = 111320, M_LON = 111320 * Math.cos((_CLAT * Math.PI) / 180);
function _distSeg(px, py, ax, ay, bx, by) {
  const dx = bx - ax, dy = by - ay;
  let t = dx || dy ? ((px - ax) * dx + (py - ay) * dy) / (dx * dx + dy * dy) : 0;
  t = t < 0 ? 0 : t > 1 ? 1 : t;
  return Math.hypot(px - (ax + t * dx), py - (ay + t * dy));
}
// distancia en metros del punto al borde del barrio
function distBarrio(f, lat, lng) {
  const x = lng * M_LON, y = lat * M_LAT;
  let best = Infinity;
  for (const p of f._polys) for (const ring of p) {
    for (let i = 0, j = ring.length - 1; i < ring.length; j = i++) {
      const d = _distSeg(x, y, ring[j][0] * M_LON, ring[j][1] * M_LAT, ring[i][0] * M_LON, ring[i][1] * M_LAT);
      if (d < best) best = d;
    }
  }
  return best;
}
// devuelve {f, dentro} con el barrio al que corresponde el punto, o null si está fuera del margen
function zonaDe(lat, lng) {
  const f = barrioAt(lat, lng);
  if (f) return { f, dentro: true };
  let mejor = null, dmin = Infinity;
  for (const g of FEATS) {
    const d = distBarrio(g, lat, lng);
    if (d < dmin) { dmin = d; mejor = g; }
  }
  return mejor && dmin <= MARGEN_M ? { f: mejor, dentro: false, d: Math.round(dmin) } : null;
}

/* ---------- almacenamiento: Supabase o modo prueba ---------- */
const reports = new Map(); // device_id -> último reporte
function upsert(r) {
  // Convertir la fecha una vez al recibir el reporte, no en cada filtro y repintado.
  r._ts = Date.parse(r.created_at);
  const cur = reports.get(r.device_id);
  if (!Number.isFinite(r._ts) || (cur && r._ts < cur._ts)) return;
  // reportes guardados sin barrio (de fuera de Asunción, antes de sumar el Gran Asunción): se ubican acá
  if (!r.barrio_id && r.lat != null) { const f = barrioAt(r.lat, r.lng); if (f) r.barrio_id = f.properties.id; }
  reports.set(r.device_id, r);
}

/* ---------- cambios de estado (progreso) ---------- */
let CAMBIOS = []; // {created_at, barrio_id, servicio, cambio}
function diffCambios(a, b) {
  if (!a || !b || new Date(b.created_at) <= new Date(a.created_at)) return [];
  const out = [], base = { created_at: b.created_at, barrio_id: b.barrio_id };
  if (a.luz !== b.luz) out.push({ ...base, servicio: "luz", cambio: b.luz ? "volvio" : "se_corto" });
  if (a.agua !== b.agua) out.push({ ...base, servicio: "agua", cambio: b.agua ? "volvio" : "se_corto" });
  const la = lvl(a), lb = lvl(b);
  if (la !== lb) out.push({ ...base, servicio: "senal", cambio: lb > la ? "mejoro" : "empeoro" });
  if (a.arbol > 0 && b.arbol === 0) out.push({ ...base, servicio: "arbol", cambio: "levantado" });
  return out;
}
function computeCambios(rows) {
  const by = {};
  for (const r of rows) (by[r.device_id] = by[r.device_id] || []).push(r);
  const out = [];
  for (const k in by) { const l = by[k].sort((x, y) => (x.created_at < y.created_at ? -1 : 1)); for (let i = 1; i < l.length; i++) out.push(...diffCambios(l[i - 1], l[i])); }
  return out;
}
function trackChange(prev, next) { const d = diffCambios(prev, next); if (d.length) CAMBIOS.push(...d); }
let cambiosAt = 0, cambiosBusy = false;
async function loadCambios(force) {
  if (cambiosBusy || (!force && Date.now() - cambiosAt < 5 * 60000)) return;
  cambiosBusy = true;
  try { CAMBIOS = (await store.loadCambios()) || []; cambiosAt = Date.now(); renderList(); } catch (e) { console.error(e); }
  finally { cambiosBusy = false; }
}

const Demo = {
  key: "sb_demo_reports",
  all() { return ls.get(this.key, []); },
  async load() { return this.all(); },
  async insert(r) {
    const list = this.all();
    const last = list.filter((x) => x.device_id === r.device_id).pop();
    if (last && Date.now() - new Date(last.created_at) < 60000) throw new Error("Esperá un minuto antes de volver a reportar.");
    const row = { ...r, created_at: new Date().toISOString() };
    list.push(row); ls.set(this.key, list); return row;
  },
  ak: "sb_demo_asist",
  async loadAsist() { return ls.get(this.ak, []); },
  async insertAsist(p) {
    const row = { ...p, id: Date.now(), created_at: new Date().toISOString(), estado: "pendiente" };
    ls.set(this.ak, [...ls.get(this.ak, []), row]);
    return row;
  },
  async marcarAsistencia(id) {
    ls.set(this.ak, ls.get(this.ak, []).map((r) => (String(r.id) === String(id) ? { ...r, estado: "atendido" } : r)));
    return true;
  },
  subscribe() { setStatus(true); },
  pk: "sb_demo_puntos", vk: "sb_demo_votos",
  async loadPuntos() { return { puntos: ls.get(this.pk, []), votos: ls.get(this.vk, []) }; },
  async insertPunto(p) { const row = { ...p, id: Date.now(), created_at: new Date().toISOString() }; ls.set(this.pk, [...ls.get(this.pk, []), row]); return row; },
  async insertVoto(v) { const row = { ...v, id: Date.now(), created_at: new Date().toISOString() }; ls.set(this.vk, [...ls.get(this.vk, []), row]); return row; },
  async loadVotosArb() { return ls.get("sb_demo_arbv", []); },
  async insertVotoArb(v) { const row = { ...v, created_at: new Date().toISOString() }; ls.set("sb_demo_arbv", [...ls.get("sb_demo_arbv", []), row]); return row; },
  async loadCambios() { return computeCambios(this.all()); },
  async stats() {
    const all = this.all(), h = Date.now() - 3600e3;
    const dev = new Map(); for (const r of all.slice().sort((a, b) => (a.created_at < b.created_at ? -1 : 1))) { const d = dev.get(r.device_id) || {}; if (!r.luz && !d.corte) d.corte = r.created_at; d.last = r; dev.set(r.device_id, d); }
    const per = [...dev.values()].filter((d) => d.corte);
    const recup = { perdieron: per.length, actualizaron: per.filter((d) => d.last.created_at > d.corte).length, recuperaron: per.filter((d) => d.last.luz).length };
    return { reportes: all.length, vecinos: dev.size, ultima_hora: all.filter((r) => new Date(r.created_at) > h).length, puntos: ls.get(this.pk, []).length, recup };
  }
};

let sb = null, statsRapidas = true, cambiosRapidos = true, votosArbOff = false;
const Supa = {
  async load() {
    const h = Math.max(3, view.hours); loadedH = h;
    const since = new Date(Date.now() - h * 3600e3).toISOString();
    // directo a la tabla (índice por fecha): mucho más liviano para la base que la vista "ultimos",
    // que se recalculaba entera en cada tanda. Acá se queda el último reporte de cada vecino.
    const out = [], visto = new Set();
    for (let from = 0; from < 80000; from += 1000) {
      const { data, error } = await sb.from("reportes").select(RCOLS)
        .gte("created_at", since).order("created_at", { ascending: false }).range(from, from + 999);
      if (error) throw error;
      for (const r of data) if (!visto.has(r.device_id)) { visto.add(r.device_id); out.push(r); }
      if (data.length < 1000) break;
    }
    return out;
  },
  async insert(r) {
    let error, status;
    try { ({ error, status } = await sb.from("reportes").insert(r)); }
    catch (x) { throw Object.assign(new Error("Sin conexión"), { offline: true }); }
    if (error && error.code === "23514" && r.barrio_id && !/^00/.test(r.barrio_id)) {   // base sin el parche 11: se guarda sin barrio
      try { ({ error, status } = await sb.from("reportes").insert({ ...r, barrio_id: null })); } catch (x) { throw Object.assign(new Error("Sin conexión"), { offline: true }); }
    }
    if (!error) return { ...r, created_at: new Date().toISOString() };
    const msg = error.message || "";
    if (/minut/i.test(msg)) throw Object.assign(new Error("Ya reportaste hace poco."), { cooldown: true });
    // sin conexión, base caída o saturada (5xx, timeout): se guarda y se reintenta solo
    if (!navigator.onLine || !status || status >= 500 || status === 408 || status === 429 || /fetch|network|Failed|timeout|upstream/i.test(msg))
      throw Object.assign(new Error("Sin conexión"), { offline: true });
    console.error("insert", status, error);
    throw new Error("No se pudo enviar (código " + (error.code || status) + "). Probá de nuevo en un rato.");
  },
  subscribe() {
    sb.channel("reportes-live")
      .on("postgres_changes", { event: "INSERT", schema: "public", table: "reportes" }, (p) => {
        if (STATS) { STATS.reportes++; STATS.ultima_hora++; }
        trackChange(reports.get(p.new.device_id), p.new);
        upsert(p.new); scheduleRender();
      })
      .on("postgres_changes", { event: "INSERT", schema: "public", table: "puntos" }, (p) => { if (!AYUDA_ON) return; addPunto(p.new); if (STATS) STATS.puntos++; renderAyuda(); })
      .on("postgres_changes", { event: "INSERT", schema: "public", table: "puntos_votos" }, (p) => { if (!AYUDA_ON) return; addVoto(p.new); renderAyuda(); })
      .on("postgres_changes", { event: "INSERT", schema: "public", table: "asistencias" }, (p) => { if (!ASIST_ON) return; addAsist(p.new); if (view.mode === "asist") renderMap(); })
      .subscribe((st) => setStatus(st === "SUBSCRIBED"));
  },
  async loadAsist() {
    const since = new Date(Date.now() - 7 * 86400e3).toISOString();
    const { data, error } = await sb.from("asistencias")
      .select("id,created_at,device_id,lat,lng,barrio_id,cats,detalle,estado")
      .gte("created_at", since).order("created_at", { ascending: false }).limit(4000);
    if (error) throw error;
    return data || [];
  },
  async insertAsist(p) {
    let error;
    try { ({ error } = await sb.from("asistencias").insert(p)); }
    catch (x) { throw new Error("Sin conexión. Probá de nuevo."); }
    if (!error) return { ...p, created_at: new Date().toISOString() };
    if (/minut/i.test(error.message || "")) throw new Error("Ya pediste ayuda hace poco.");
    throw new Error("No se pudo enviar (" + (error.code || "?") + "). Probá de nuevo en un rato.");
  },
  async marcarAsistencia(id) {
    const { error } = await sb.rpc("asistencia_resuelta", { p_id: Number(id), p_device: deviceId });
    if (!error) return true;
    if (/function|does not exist|schema cache/i.test(error.message || ""))
      throw new Error("Falta actualizar la base (función asistencia_resuelta).");
    throw new Error("No se pudo guardar. Probá de nuevo.");
  },
  async loadPuntos() {
    const since = new Date(Date.now() - 30 * 86400e3).toISOString(), vs = new Date(Date.now() - 72 * 3600e3).toISOString();
    const [a, b] = await Promise.all([
      sb.from("puntos").select("*").gte("created_at", since).order("created_at", { ascending: false }).limit(3000),
      sb.from("puntos_votos").select("punto_id,device_id,activo,created_at").gte("created_at", vs).order("created_at", { ascending: false }).limit(10000)
    ]);
    if (a.error) throw a.error; if (b.error) throw b.error;
    return { puntos: a.data, votos: b.data };
  },
  async insertPunto(p) {
    let { data, error } = await sb.from("puntos").insert(p).select().single();
    if (error && error.code === "23514" && p.barrio_id && !/^00/.test(p.barrio_id)) ({ data, error } = await sb.from("puntos").insert({ ...p, barrio_id: null }).select().single());
    if (error) throw new Error(/minut/i.test(error.message) ? "Ya cargaste un punto hace poco. Esperá unos minutos." : "No se pudo publicar. Revisá tu conexión e intentá de nuevo.");
    return data;
  },
  // confirmaciones de árboles: "sigue ahí" / "ya lo levantaron" (idea de @oscarnortiz, PR #6)
  async loadVotosArb() {
    if (votosArbOff) return [];
    const since = new Date(Date.now() - 48 * 3600e3).toISOString();
    const out = [];
    for (let from = 0; from < 20000; from += 1000) {
      const { data, error } = await sb.from("arboles_votos").select("zona,sigue,device_id,created_at")
        .gte("created_at", since).order("created_at", { ascending: false }).range(from, from + 999);
      if (error) {
        if (error.code === "42P01" || error.code === "PGRST205") { votosArbOff = true; return []; }
        throw error;
      }
      out.push(...data);
      if (data.length < 1000) break;
    }
    return out;
  },
  async insertVotoArb(v) {
    const { error } = await sb.from("arboles_votos").insert(v);
    if (error) throw new Error(/Ya marcaste|Esperá un minuto/.test(error.message || "") ? error.message.replace(/^.*?(Ya marcaste|Esperá un minuto)/, "$1") + "." : "No se pudo guardar. Probá de nuevo.");
    return { ...v, created_at: new Date().toISOString() };
  },
  async insertVoto(v) {
    const { error } = await sb.from("puntos_votos").insert(v);
    if (error) throw new Error(/poco/i.test(error.message) ? "Ya confirmaste este punto hace poco." : "No se pudo enviar. Revisá tu conexión.");
    return { ...v, created_at: new Date().toISOString() };
  },
  // contadores: primero la copia guardada (parche 8, liviana); si no existe, la vista completa
  async stats() {
    if (statsRapidas) {
      const { data, error } = await sb.rpc("estadisticas_rapidas");
      if (!error && data && data.vecinos != null) return data;
      statsRapidas = false;
    }
    const { data, error } = await sb.from("estadisticas").select("*").single(); if (error) throw error; return data;
  },
  async loadNuevos(sinceIso) {
    const { data, error } = await sb.from("reportes").select(RCOLS)
      .gt("created_at", sinceIso).order("created_at", { ascending: true }).limit(1000);
    if (error) throw error; return data;
  },
  async loadCambios() {
    // primero la copia guardada ; si no existe, la vista
    if (cambiosRapidos) {
      const { data, error } = await sb.rpc("cambios_rapidos");
      if (!error && Array.isArray(data)) return data;
      cambiosRapidos = false;
    }
    const since = new Date(Date.now() - 24 * 3600e3).toISOString();
    const { data, error } = await sb.from("cambios").select("created_at,barrio_id,servicio,cambio").gte("created_at", since).order("created_at", { ascending: false }).limit(20000);
    if (error) throw error; return data;
  }
};
const store = DEMO ? Demo : Supa;
if (!DEMO) sb = window.supabase.createClient(C.SUPABASE_URL, C.SUPABASE_ANON_KEY);

/* ---------- estado de la vista ---------- */
const view = { mode: "asist", op: "", hours: 2, pts: false, bar: true, ay: false, sort: "crit", col: "" };
// capas que el vecino prendió o apagó (se recuerdan en este equipo)
var CAPAS = (() => { try { return JSON.parse(localStorage.getItem("sb_capas")) || {}; } catch (e) { return {}; } })();
if (typeof CAPAS.bar === "boolean") view.bar = CAPAS.bar;
if (typeof CAPAS.pts === "boolean") view.pts = CAPAS.pts;
if (typeof CAPAS.ay === "boolean") view.ay = CAPAS.ay;
function saveCapas() { try { localStorage.setItem("sb_capas", JSON.stringify({ bar: view.bar, pts: view.pts, ay: view.ay, arb: typeof arbOn !== "undefined" ? arbOn : false })); } catch (e) {} }
let live = false, lastLoad = null, loadedH = 0;
function setStatus(on) { live = on; renderLive(); }
// aviso automático: aparece si la base no responde y se va solo cuando vuelve
function renderAvisos() {
  const down = !DEMO && loadErr;
  if ($("#avisoDb").hidden === !down) return;
  $("#avisoDb").hidden = !down;
}
if (C.AVISO) { $("#avisoMan").textContent = C.AVISO; $("#avisoMan").hidden = false; }
const POLL = !DEMO && C.TIEMPO_REAL === false;
let lastPoll = 0, loadErr = false, pollFails = 0, slowLoad = false;
const agoShort = (t) => { const s = Math.round((Date.now() - t) / 1000); return s < 60 ? "recién" : "hace " + Math.round(s / 60) + " min"; };
// modo liviano: trae solo lo nuevo desde el último reporte visto
let polling = false;
async function pollNuevos() {
  if (!POLL || polling || document.visibilityState !== "visible" || !lastLoad) return;
  polling = true;
  try {
    let max = 0; for (const r of reports.values()) if (r._ts > max) max = r._ts;
    const since = new Date((max || Date.now() - 3600e3) - 1000).toISOString();
    const rows = await store.loadNuevos(since);
    for (const r of rows) {
      const prev = reports.get(r.device_id);
      if (prev && prev.created_at >= r.created_at) continue;
      if (STATS) { STATS.reportes++; STATS.ultima_hora++; }
      trackChange(prev, r); upsert(r);
    }
    lastPoll = Date.now(); loadErr = false; pollFails = 0;
    if (rows.length) scheduleRender(); else renderLive();
  } catch (e) { console.error(e); pollFails++; if (pollFails >= 2) loadErr = true; renderLive(); }
  finally { polling = false; }
}
let STATS = null;
const perTxt = () => (view.hours < 1 ? "los últimos " + Math.round(view.hours * 60) + " min" : view.hours === 1 ? "la última hora" : "las últimas " + view.hours + " h");
const perShort = () => (view.hours < 1 ? Math.round(view.hours * 60) + " min" : view.hours + " h");
const fmt = (n) => Number(n || 0).toLocaleString("es-PY");
function renderLive() {
  try { renderAvisos(); } catch (e) {}
  $("#liveDot").classList.toggle("on", live);
  // si el canal en vivo está lleno o caído pero los datos cargan, se actualiza cada pocos minutos
  const pre = live ? (DEMO ? "Prueba" : "En vivo") : lastLoad ? (POLL ? "Actualizado " + agoShort(lastPoll || lastLoad) : "Se actualiza cada 3 min") : loadErr ? "Reconectando…" : slowLoad ? "Cargando, hay mucha gente conectada…" : "Conectando…";
  if (!STATS) { $("#liveTxt").textContent = pre; return; }
  $("#liveTxt").textContent = STATS.vecinos < 25
    ? pre + " · " + fmt(STATS.vecinos) + " vecinos reportaron. ¡Sumate!"
    : pre + " · " + fmt(STATS.vecinos) + " vecinos · " + fmt(STATS.ultima_hora) + " en la última hora";
}
async function loadStats() { try { STATS = await store.stats(); renderLive(); renderStatsBox(); if (typeof renderArbRes === "function") renderArbRes(); } catch (e) { console.error(e); } }
function current() {
  const cut = Date.now() - view.hours * 3600e3;
  const all = [];
  for (const r of reports.values()) if (r._ts >= cut) all.push(r);
  return all;
}

/* ---------- agregación por barrio ---------- */
function aggregate(all = current()) {
  const A = {};
  for (const f of FEATS) A[f.properties.id] = { n: 0, luz0: 0, agua0: 0, sen0: 0, sen1: 0, rec: 0, desdeCorte: 0, ops: {}, last: null };
  for (const r of all) {
    const a = A[r.barrio_id]; if (!a) continue;
    a.n++;
    if (!r.luz) { a.luz0++; if (r.recorte) a.rec++; else if (r.sin_luz_desde) a.desdeCorte++; }
    if (!r.agua) a.agua0++;
    const L = lvl(r);
    if (L === 0) a.sen0++; else if (L === 1) a.sen1++;
    if (r.operadora) {
      const o = a.ops[r.operadora] || (a.ops[r.operadora] = { n: 0, l: [0, 0, 0], last: null });
      o.n++; o.l[L]++;
      if (!o.last || r.created_at > o.last) o.last = r.created_at;
    }
    if (!a.last || r.created_at > a.last) a.last = r.created_at;
  }
  for (const id in A) {
    const a = A[id];
    a.sen = a.n ? (a.sen0 + 0.5 * a.sen1) / a.n : 0; // problemas de señal: sin señal cuenta 1, intermitente 0,5
    a.crit = a.n ? (0.5 * a.luz0 + 0.35 * a.agua0) / a.n + 0.15 * a.sen : 0;
  }
  return A;
}
function value(a) {
  if (view.mode === "luz") return a.n >= MIN ? a.luz0 / a.n : null;
  if (view.mode === "agua") return a.n >= MIN ? a.agua0 / a.n : null;
  if (view.mode === "senal") {
    if (view.op) { const o = a.ops[view.op]; return o && o.n >= MIN ? (o.l[0] + 0.5 * o.l[1]) / o.n : null; }
    return a.n >= MIN ? a.sen : null;
  }
  return a.n >= MIN ? a.crit : null;
}
const colorFor = (v) => (v == null ? COL.nd : v >= 0.6 ? COL.bad : v >= 0.3 ? COL.mid : COL.ok);

/* ---------- asistencia: pedidos de ayuda ---------- */
// Un vecino marca qué necesita (agua, abrigo, medicamentos…) y el pedido queda en el mapa.
// El semáforo de este modo cuenta pedidos abiertos: más pedidos, más rojo.
const ASIST_ON = C.ASISTENCIA !== false;
const ASIST_CATS = Array.isArray(C.ASISTENCIA_CATS) ? C.ASISTENCIA_CATS.slice() : [];
const ASIST_NIVEL = C.ASISTENCIA_NIVEL || { rojo: 5, amarillo: 2 };
const ASIST_COL = C.ASISTENCIA_COLOR || "#7c3aed";   // violeta: distinto de rojo/amarillo/verde de los reportes
const ASISTENCIA = new Map();   // id -> pedido {id, created_at, device_id, lat, lng, barrio_id, cats, detalle, estado}
let AST = null;                  // agregado por barrio; se rehace cuando cambian los pedidos
let asistPtsDirty = true;        // los puntos del mapa se redibujan cuando cambian los pedidos
function asistAgg() {
  const A = {};
  for (const f of FEATS) A[f.properties.id] = { n: 0, cats: {}, last: null };
  for (const p of ASISTENCIA.values()) {
    if (p.estado === "atendido") continue;      // resuelto: deja de pintar el barrio
    const a = A[p.barrio_id]; if (!a) continue;
    a.n++;
    for (const c of (p.cats || [])) a.cats[c] = (a.cats[c] || 0) + 1;
    if (!a.last || p.created_at > a.last) a.last = p.created_at;
  }
  return A;
}
const asistDe = (id) => (AST || (AST = asistAgg()))[id] || { n: 0, cats: {}, last: null };
function colorAsist(a) {
  if (!a.n) return COL.nd;
  return a.n >= ASIST_NIVEL.rojo ? COL.bad : a.n >= (ASIST_NIVEL.amarillo || 1) ? COL.mid : COL.ok;
}
function addAsist(p) {
  if (!p || p.id == null) return;
  const k = String(p.id), prev = ASISTENCIA.get(k);
  if (prev && prev.created_at > p.created_at) return;
  if (!p.barrio_id && p.lat != null) { const f = barrioAt(p.lat, p.lng); if (f) p.barrio_id = f.properties.id; }
  ASISTENCIA.set(k, p); AST = null; asistPtsDirty = true;
}
let asistAt = 0, asistBusy = false;
async function loadAsistencia(force) {
  if (!ASIST_ON || asistBusy) return;
  if (!force && Date.now() - asistAt < 5 * 60000) return;
  asistBusy = true;
  try {
    const rows = (await store.loadAsist()) || [];
    ASISTENCIA.clear(); rows.forEach(addAsist);
    AST = null; asistAt = Date.now(); asistPtsDirty = true;
    renderAsistLista();
    if (view.mode === "asist") { renderMap(); }
  } catch (e) { console.warn("asistencia", e); }
  finally { asistBusy = false; }
}
// Pedidos puntuales en el mapa. Van en violeta para no confundirlos con los
// puntos de reporte (rojo/amarillo/verde) ni con los corazones de puntos de ayuda.
const asistLayer = L.layerGroup();
function renderAsistPts() {
  if (!ASIST_ON || !asistPtsDirty) return;
  asistPtsDirty = false;
  asistLayer.clearLayers();
  for (const p of ASISTENCIA.values()) {
    if (p.estado === "atendido" || p.lat == null || p.lng == null) continue;
    const f = p.barrio_id ? BY_ID[p.barrio_id] : null;
    const cats = (p.cats || []).join(" · ");
    const mk = L.circleMarker([p.lat, p.lng], {
      radius: 7, color: "#ffffff", weight: 2, opacity: 1, fillColor: ASIST_COL, fillOpacity: 0.95,
    });
    mk.bindPopup(`<div class="pp"><h3>Pedido de asistencia</h3>
      <div class="m">${f ? esc(nomB(f)) : "Sin barrio"} · ${esc(ago(p.created_at))}</div>
      <div style="margin-top:4px">${esc(cats)}</div>
      ${p.detalle ? `<div class="m" style="margin-top:6px">${esc(p.detalle)}</div>` : ""}</div>`, { maxWidth: 260 });
    mk.addTo(asistLayer);
  }
}

/* ---------- mapa ---------- */
const map = L.map("map", { zoomControl: false, preferCanvas: true, attributionControl: true }).setView([-24.0888, -57.0788], 14);
const dark = matchMedia("(prefers-color-scheme: dark)").matches;
// Fondo de calles: OpenStreetMap (libre, sin clave). Si falla, pasa solo a OSM Humanitario.
const ATTR = '&copy; <a href="https://www.openstreetmap.org/copyright">OpenStreetMap</a> · Barrios: INE 2022';
const TILES = [
  { url: "https://tile.openstreetmap.org/{z}/{x}/{y}.png", o: { maxZoom: 19, updateWhenIdle: true, updateWhenZooming: false, attribution: ATTR } }, // calles: solo al terminar de mover o hacer zoom (@marioungui, #13)
  { url: "https://{s}.tile.openstreetmap.fr/hot/{z}/{x}/{y}.png", o: { maxZoom: 19, updateWhenIdle: true, updateWhenZooming: false, subdomains: "abc", attribution: ATTR + ' · <a href="https://www.hotosm.org/">HOT</a>' } }
];
let tileIdx = 0, tileErr = 0, tileOk = 0;
let base = L.tileLayer(TILES[0].url, TILES[0].o);
function wireTiles(l) {
  l.on("tileload", () => tileOk++);
  l.on("tileerror", () => {
    if (++tileErr >= 4 && tileOk < 2 && tileIdx < TILES.length - 1) {
      map.removeLayer(l); tileIdx++; tileErr = tileOk = 0;
      base = L.tileLayer(TILES[tileIdx].url, TILES[tileIdx].o); wireTiles(base); base.addTo(map).bringToBack();
    }
  });
}
wireTiles(base); base.addTo(map);
const REPO = /^https:\/\//.test(C.REPO_URL || "") ? C.REPO_URL : "";
map.attributionControl.setPrefix("Iniciativa ciudadana · <a href=\"terminos.html\" target=\"_blank\" rel=\"noopener\">Términos</a>" + (REPO ? ` · <a href="${esc(REPO)}" target="_blank" rel="noopener">Código abierto</a>` : ""));
L.control.zoom({ position: "topright" }).addTo(map);
let AGG = aggregate();
const layer = L.geoJSON(window.BARRIOS, {
  style: () => ({ color: dark ? "#0d1014" : "#ffffff", weight: 1.2, fillColor: COL.nd, fillOpacity: 0.55 }),
  onEachFeature: (f, l) => l.on("click", (e) => openPopup(f, e.latlng))
}).addTo(map);

// Los puntos no son interactivos. Dibujarlos en teselas evita crear, mover y
// borrar una capa de Leaflet por vecino. La capa de barrios sigue recibiendo los toques.
const ptsLayer = L.gridLayer({ pane: "overlayPane", zIndex: 110, noWrap: true, keepBuffer: 1 });
const escalaPt = L.Browser.retina ? 2 : 1;
const iconosPt = new Map();
let puntosMapa = [], zoomPuntos = null;
const puntosPorTesela = new Map();
function iconoPt(color) {
  if (!iconosPt.has(color)) {
    const canvas = document.createElement("canvas");
    canvas.width = canvas.height = 10 * escalaPt;
    const ctx = canvas.getContext("2d");
    ctx.scale(escalaPt, escalaPt);
    ctx.arc(5, 5, 4, 0, 2 * Math.PI);
    ctx.globalAlpha = 0.95; ctx.fillStyle = color; ctx.fill();
    ctx.globalAlpha = 1; ctx.strokeStyle = "#fff"; ctx.stroke();
    iconosPt.set(color, canvas);
  }
  return iconosPt.get(color);
}
// Indexar una vez por zoom. Al desplazar el mapa, cada tesela lee solo sus puntos.
function indexarPuntos(z, size) {
  zoomPuntos = z;
  puntosPorTesela.clear();
  const scale = map.getZoomScale(z, 0);
  for (const p of puntosMapa) {
    const px = Math.round(p.x * scale), py = Math.round(p.y * scale);
    // Un círculo de radio 4 con borde blanco puede cruzar hasta cuatro teselas.
    for (let x = Math.floor((px - 5) / size); x <= Math.floor((px + 4) / size); x++) {
      for (let y = Math.floor((py - 5) / size); y <= Math.floor((py + 4) / size); y++) {
        const key = x + ":" + y;
        if (!puntosPorTesela.has(key)) puntosPorTesela.set(key, []);
        puntosPorTesela.get(key).push(p);
      }
    }
  }
}
ptsLayer.createTile = function ({ x, y, z }) {
  const size = this.getTileSize().x;
  if (zoomPuntos !== z) indexarPuntos(z, size);
  const puntos = puntosPorTesela.get(x + ":" + y);
  if (!puntos) return document.createElement("div");
  const tile = document.createElement("canvas");
  tile.width = tile.height = size * escalaPt;
  const ctx = tile.getContext("2d"), scale = map.getZoomScale(z, 0);
  for (const p of puntos) {
    const dx = Math.round(p.x * scale) - x * size, dy = Math.round(p.y * scale) - y * size;
    ctx.drawImage(p.icon, (dx - 5) * escalaPt, (dy - 5) * escalaPt);
  }
  return tile;
};
function renderPuntos(all) {
  puntosMapa = []; puntosPorTesela.clear(); zoomPuntos = null;
  if (!view.pts) { ptsLayer.remove(); return; }
  for (const r of all) {
    if (view.mode === "senal" && view.op && r.operadora !== view.op) continue;
    const bad = view.mode === "agua" ? !r.agua : view.mode === "senal" ? lvl(r) === 0 : !r.luz;
    const mid = view.mode === "senal" && lvl(r) === 1;
    // Mismo desplazamiento por vecino y orden de dibujo en todos los niveles de zoom.
    const j = ((parseInt(String(r.device_id).slice(-4), 36) || 0) % 97 / 97 - 0.5) * 0.0008;
    const p = map.project([r.lat + j, r.lng - j], 0);
    puntosMapa.push({ x: p.x, y: p.y, icon: iconoPt(bad ? COL.bad : mid ? COL.mid : COL.ok) });
  }
  if (map.hasLayer(ptsLayer)) ptsLayer.redraw();
  else ptsLayer.addTo(map);
}

function popupHtml(f) {
  const a = AGG[f.properties.id];
  const as = ASIST_ON ? asistDe(f.properties.id) : null;
  const rows = [];
  if (a.n) {
    rows.push(["Sin luz", a.luz0, a.n], ["Sin agua", a.agua0, a.n], ["Sin señal", a.sen0, a.n], ["Señal va y viene", a.sen1, a.n]);
  }
  const opRows = OPS.filter((o) => a.ops[o]).map((o) => { const l = a.ops[o].l; return `<tr><td>${opDot(o)}${esc(o)}</td><td>${l[2]} buena · ${l[1]} va y viene · ${l[0]} sin</td></tr>`; }).join("");
  const cut = Date.now() - view.hours * 3600e3;
  const cb = CAMBIOS.filter((c) => c.barrio_id === f.properties.id && c.servicio === "luz" && new Date(c.created_at).getTime() >= cut);
  const v1 = cb.filter((c) => c.cambio === "volvio").length, v0 = cb.length - v1;
  const ab = ARBOL_ON ? arbolPorBarrio()[f.properties.id] : null;
  const arow = ab ? `<tr><td>Árboles confirmados</td><td>${ab.cuadras} punto${ab.cuadras > 1 ? "s" : ""}${ab.graves ? ` · <span style="color:#d7263d">${ab.graves} urgente${ab.graves > 1 ? "s" : ""}</span>` : ""}</td></tr>` : "";
  const crow = arow + (v1 || v0 ? `<tr><td>Cambios de luz (${perShort()})</td><td><span style="color:#1f9d55">▲ ${v1} volvió</span> · <span style="color:#d7263d">▼ ${v0} se cortó</span></td></tr>` : "");
  const hrow = crow + (a.desdeCorte ? `<tr><td>Avisaron desde cuándo</td><td>${a.desdeCorte} vecinos</td></tr>` : "") +
    (a.rec ? `<tr><td>Volvió y se cortó otra vez</td><td>${a.rec} vecino${a.rec > 1 ? "s" : ""}</td></tr>` : "");
  return `<div class="pp"><h3>${esc(nomB(f))}</h3>
    <div class="m">${a.n ? a.n + " reporte" + (a.n > 1 ? "s" : "") + " · último " + ago(a.last) : "Sin reportes en " + perTxt()}${a.n && a.n < MIN ? " · pocos datos todavía" : ""}${value(a) != null && frescura(a) === 2 ? " · color tenue: sin reportes en este filtro hace más de 3 h" : ""}</div>
    ${a.n ? `<table>${rows.map(([t, x, n]) => `<tr><td>${t}</td><td>${pct(x / n)} (${x}/${n})</td></tr>`).join("")}${hrow}${opRows}</table>` : ""}
    ${as && as.n ? `<table><tr><td><b>Piden ayuda</b></td><td>${as.n} pedido${as.n > 1 ? "s" : ""}</td></tr>${Object.entries(as.cats).sort((x, y) => y[1] - x[1]).map(([c, n]) => `<tr><td>${esc(c)}</td><td>${n}</td></tr>`).join("")}</table>` : ""}
  </div>`;
}
// el recuadro del barrio queda abierto cuando llegan reportes nuevos: se actualiza su contenido
// (idea y solución de @curcov, PR #1)
let popupFeat = null, popupB = null;
function openPopup(f, latlng) {
  loadCambios();
  const p = L.popup({ maxWidth: 280, maxHeight: Math.max(220, Math.round(innerHeight * 0.55)), autoPanPaddingTopLeft: [10, TOPPAD], autoPanPaddingBottomRight: [10, 90] })
    .setLatLng(latlng || layer.getLayers().find((l) => l.feature === f).getBounds().getCenter())
    .setContent(popupHtml(f));
  p.openOn(map);   // cierra el anterior (y dispara su popupclose) antes de registrar este
  popupFeat = f; popupB = p;
}
map.on("popupopen", () => $("#legend").classList.add("hide"));
map.on("popupclose", (e) => { if (e.popup === popupB) { popupFeat = null; popupB = null; } $("#legend").classList.remove("hide"); });

// frescura (idea de @mkipp77-lab, PR #10): el color es más fuerte cuanto más reciente es el último reporte del barrio.
// No cambia ningún porcentaje: solo la intensidad. Fuerte: última hora · medio: 1 a 3 h · tenue: más de 3 h.
const FRESCO = [1, 0.62, 0.36];
function frescura(a) {
  const last = view.mode === "senal" && view.op ? a?.ops[view.op]?.last : a?.last;
  if (!last) return 0;
  const h = (Date.now() - Date.parse(last)) / 3600e3;
  return h < 1 ? 0 : h < 3 ? 1 : 2;
}
function renderMap(actualizarPuntos = true) {
  const fade = typeof arbOn !== "undefined" && arbOn ? 0.35 : 1;
  layer.setStyle((f) => {
    if (!view.bar) return { fillOpacity: 0, opacity: 0.35 };
    if (view.mode === "asist") {
      const a = asistDe(f.properties.id);
      return { fillColor: colorAsist(a), fillOpacity: a.n ? 0.68 : 0.25, opacity: 1 };
    }
    const v = value(AGG[f.properties.id]);
    return { fillColor: colorFor(v), fillOpacity: (v == null ? 0.25 : 0.68 * FRESCO[frescura(AGG[f.properties.id])]) * fade, opacity: 1 };
  });
  renderLegend();
  // los pedidos puntuales solo se muestran en el modo Asistencia
  if (view.mode === "asist") {
    renderAsistPts();
    if (!map.hasLayer(asistLayer)) asistLayer.addTo(map);
  } else if (map.hasLayer(asistLayer)) asistLayer.remove();
  if (view.pts && actualizarPuntos) {
    renderPuntos(current());
  }
  if (popupB && popupFeat) { const h = popupHtml(popupFeat); if (h !== popupB.getContent()) popupB.setContent(h); }
}
// Leyenda: completa en pantallas anchas (compu) y compacta en celulares, donde el espacio vale más
const LEG_ANCHA = matchMedia("(min-width: 900px)");
function legendFull() {
  const t = { general: "Estado general", luz: "Sin luz", agua: "Sin agua", senal: view.op ? "Problemas de señal " + view.op : "Problemas de señal", asist: "Pedidos de asistencia" }[view.mode];
  const r = view.mode === "general"
    ? [["bad", "Crítico"], ["mid", "Complicado"], ["ok", "Mayormente bien"]]
    : view.mode === "asist"
      ? [["bad", ASIST_NIVEL.rojo + " o más pedidos"], ["mid", (ASIST_NIVEL.amarillo || 1) + " a " + (ASIST_NIVEL.rojo - 1) + " pedidos"], ["ok", "1 pedido"]]
      : [["bad", "60% o más"], ["mid", "30 a 59%"], ["ok", "Menos de 30%"]];
  const vacio = view.mode === "asist" ? "Sin pedidos" : MIN <= 1 ? "Sin reportes" : "Menos de " + MIN + " reportes";
  const est = view.bar || view.pts ? `<b>${esc(t)}</b>${r.map(([c, l]) => `<div><i style="background:${COL[c]}"></i>${l}</div>`).join("")}<div><i style="background:${COL.nd}"></i>${vacio}</div>${view.mode === "asist" ? `<div><i style="background:${ASIST_COL};border-radius:50%"></i>Pedido puntual</div>` : ""}${view.bar && view.mode !== "asist" ? `<div class="frl"><span>${FRESCO.map((o) => `<i style="background:${COL.mid};opacity:${o}"></i>`).join("")}</span>Más fuerte = más reciente</div><small class="frs">Fuerte: última hora · tenue: más de 3 h</small>` : ""}` : "";
  const arb = typeof arbOn !== "undefined" && arbOn
    ? `<b${est ? ' style="margin-top:6px"' : ""}>Árboles caídos</b>${[[1, "En la vereda"], [2, "Ocupa un carril"], [3, "Corta el paso"], [4, "Sobre cables ⚡"]].map(([v, l]) => `<div><i class="ar" style="border-color:${ARB_COL[v]}"></i>${l}</div>`).join("")}` : "";
  return est + arb;
}
LEG_ANCHA.addEventListener("change", () => renderLegend());
function renderLegend() {
  if (LEG_ANCHA.matches) {
    const h = legendFull(); $("#legend").classList.add("full"); $("#legend").innerHTML = h; $("#legend").style.display = h ? "" : "none"; return;
  }
  $("#legend").classList.remove("full");
  // compacta: una fila de colores y, debajo, la intensidad por frescura (ocupa ~45 px en vez de ~150)
  const t = { general: "", luz: "Sin luz", agua: "Sin agua", senal: view.op ? "Señal " + view.op : "Sin señal", asist: "Asistencia" }[view.mode];
  const r = view.mode === "general"
    ? [["bad", "Crítico"], ["mid", "Complicado"], ["ok", "Bien"]]
    : view.mode === "asist"
      ? [["bad", "≥" + ASIST_NIVEL.rojo], ["mid", (ASIST_NIVEL.amarillo || 1) + "–" + (ASIST_NIVEL.rojo - 1)], ["ok", "1"]]
      : [["bad", "60% o más"], ["mid", "30–59%"], ["ok", "&lt;30%"]];
  const it = (bg, l) => `<span><i style="background:${bg}"></i>${l}</span>`;
  const est = view.bar || view.pts
    ? `<div class="l1">${t ? `<b>${esc(t)}</b>` : ""}${r.map(([c, l]) => it(COL[c], l)).join("")}</div>` +
      `<div class="l2">${it(COL.nd, view.mode === "asist" ? "Sin pedidos" : "Pocos datos")}${view.mode === "asist" ? `<span><i style="background:${ASIST_COL};border-radius:50%"></i>Pedido puntual</span>` : ""}${view.bar && view.mode !== "asist" ? `<span><span class="fr">${FRESCO.map((o) => `<i style="background:${COL.mid};opacity:${o}"></i>`).join("")}</span>Más fuerte = más reciente</span>` : ""}</div>`
    : "";
  const arb = typeof arbOn !== "undefined" && arbOn
    ? `<div class="l1"><b>Árboles</b>${[[1, "Vereda"], [2, "Carril"], [3, "Corta paso"], [4, "Cables"]].map(([v, l]) => `<span><i class="ar" style="border-color:${ARB_COL[v]}"></i>${l}</span>`).join("")}</div>` : "";
  $("#legend").innerHTML = est + arb;
  $("#legend").style.display = est || arb ? "" : "none";
}

/* ---------- Resumen: período, novedad y ciudades ---------- */
function renderPeriodo() {
  const sel = $("#win"), el = $("#perRes"); if (!el || !sel) return;
  if (!el.children.length) {
    el.innerHTML = [...sel.options].map((o) => `<button data-v="${esc(o.value)}" aria-pressed="false">${esc(o.textContent)}</button>`).join("");
    el.addEventListener("click", (e) => { const b = e.target.closest("button[data-v]"); if (!b) return; sel.value = b.dataset.v; sel.dispatchEvent(new Event("change")); });
  }
  [...el.children].forEach((b) => b.setAttribute("aria-pressed", b.dataset.v === sel.value));
  $("#perExp").textContent = `Cifras con el último reporte de cada vecino en ${perTxt()}. Elegí otro período arriba.`;
  const nov = (C.NOVEDADES || [])[0], nb = $("#novRes");
  if (nb && nov) { nb.hidden = false; nb.innerHTML = `<div class="nt"><b>Novedad ${esc(nov.fecha)}</b>${esc(nov.titulo || nov.texto)}</div>`; }
}
function renderCiudades(all) {
  const el = $("#ciud"); if (!el) return;
  const by = {};
  for (const f of FEATS) {
    const c = f.properties.ciudad || CIUDAD, a = AGG[f.properties.id]; if (!a) continue;
    const o = by[c] || (by[c] = { c, n: 0, luz0: 0, agua0: 0, sen0: 0, sen1: 0 });
    o.n += a.n; o.luz0 += a.luz0; o.agua0 += a.agua0; o.sen0 += a.sen0; o.sen1 += a.sen1;
  }
  const L = Object.values(by).filter((o) => o.n).sort((x, y) => y.n - x.n);
  if (L.length < 2) { el.hidden = true; return; }
  el.hidden = false;
  const v = (o) => { if (o.n < MIN) return null; const sen = (o.sen0 + 0.5 * o.sen1) / o.n;
    return view.mode === "luz" ? o.luz0 / o.n : view.mode === "agua" ? o.agua0 / o.n : view.mode === "senal" ? sen : 0.5 * o.luz0 / o.n + 0.35 * o.agua0 / o.n + 0.15 * sen; };
  el.innerHTML = `<b>Por ciudad</b><div class="ch"><span></span><span>sin luz</span><span></span></div>${L.map((o) => { const p = o.luz0 / o.n;
    return `<button data-ciudad="${esc(o.c)}"><span class="cn">${esc(o.c)}<small>${fmt(o.n)} vecinos</small></span><span class="cb"><i style="width:${Math.round(p * 100)}%;background:${colorFor(o.n >= MIN ? p : null)}"></i></span><span class="cp">${pct(p)}</span></button>`; }).join("")}${otrasZonas(all)}`;
}
// vecinos fuera de las 10 ciudades: suman al total pero no pintan ningún barrio
function otrasZonas(all) {
  let n = 0, l0 = 0;
  for (const r of all) if (!BY_ID[r.barrio_id]) { n++; if (!r.luz) l0++; }
  if (!n) return "";
  const p = l0 / n;
  return `<div class="otras"><span class="cn">Otras zonas<small>${fmt(n)} vecinos fuera de estas ciudades: suman al total, no al semáforo</small></span><span class="cb"><i style="width:${Math.round(p * 100)}%;background:${colorFor(n >= MIN ? p : null)}"></i></span><span class="cp">${pct(p)}</span></div>`;
}
document.addEventListener("click", (e) => {
  const b = e.target.closest(".ciud button[data-ciudad]"); if (!b) return;
  const l = ciudLayer.getLayers().find((x) => x.feature.properties.nombre === b.dataset.ciudad);
  closeSheets(); if (l) map.fitBounds(l.getBounds(), { paddingTopLeft: [10, TOPPAD], paddingBottomRight: [10, 90] });
});
let verTodos = false;
$("#verTodos").addEventListener("click", () => { verTodos = true; renderList(true); });

/* ---------- lista de barrios ---------- */
let arbolesEnLista = {};
function renderList(forzar, all) {
  if (!forzar && !$("#sheetList").classList.contains("show")) return;   // cerrada: se arma al abrirla
  all = all || current();
  const cells = ARBOL_ON ? arbolCells(all) : [];
  arbolesEnLista = arbolPorBarrio(cells);
  renderPeriodo(); renderCharts(all); renderProgreso(cells); renderArbRes(cells); renderCiudades(all);
  $("#stats").innerHTML = `<div class="stat wide"><b>${fmt(all.length)}</b><span>vecinos reportaron en ${perTxt()}</span></div>`;
  renderRanking();
}
// Al escribir, solo cambia la lista de barrios. No volver a procesar todos los reportes.
function renderRanking() {
  const ids = FEATS.map((f) => f.properties.id);
  const nm = (id) => nomB(BY_ID[id]);
  const ABB = arbolesEnLista;
  const cmp = {
    crit: (x, y) => value(AGG[y]) - value(AGG[x]) || AGG[y].n - AGG[x].n,
    arb: (x, y) => ((ABB[y] || {}).graves || 0) - ((ABB[x] || {}).graves || 0) || ((ABB[y] || {}).cuadras || 0) - ((ABB[x] || {}).cuadras || 0),
    ok: (x, y) => value(AGG[x]) - value(AGG[y]) || AGG[y].n - AGG[x].n,
    n: (x, y) => AGG[y].n - AGG[x].n || value(AGG[y]) - value(AGG[x]),
    az: (x, y) => nm(x).localeCompare(nm(y), "es")
  }[view.sort];
  const band = (v) => (v >= 0.6 ? "bad" : v >= 0.3 ? "mid" : "ok");
  const withData = (id) => value(AGG[id]) != null && (!view.col || band(value(AGG[id])) === view.col);
  const q = $("#q").value.trim().toLowerCase().normalize("NFD").replace(/\p{Diacritic}/gu, "");
  const match = (id) => !q || nomB(BY_ID[id]).toLowerCase().normalize("NFD").replace(/\p{Diacritic}/gu, "").includes(q);
  const item = (id) => {
    const a = AGG[id], v = value(a), f = BY_ID[id];
    const b = (lbl, x) => `<div style="white-space:nowrap">${lbl} ${a.n ? pct(x / a.n) : "–"}<div class="bar"><i style="width:${a.n ? (x / a.n) * 100 : 0}%"></i></div></div>`;
    return `<li><button data-id="${esc(id)}"><span class="sw" style="background:${colorFor(v)}"></span><span class="nm">${esc(nomB(f))}</span><span class="n">${a.n} rep.${ABB[id] ? ` · <span class="na" style="color:${ABB[id].graves ? COL.bad : "inherit"}">${ABB[id].cuadras} árbol${ABB[id].cuadras > 1 ? "es" : ""} conf.</span>` : ""}</span>
      ${a.n ? `<span class="bars">${b("Sin luz", a.luz0)}${b("Sin agua", a.agua0)}${b("Mala señal", a.sen0 + 0.5 * a.sen1)}</span>` : ""}</button></li>`;
  };
  // sin búsqueda: los 5 más críticos; con búsqueda: todos los que coinciden (también los de pocos reportes)
  const lista = q
    ? ids.filter(match).sort((x, y) => (value(AGG[y]) ?? -1) - (value(AGG[x]) ?? -1) || nm(x).localeCompare(nm(y), "es")).slice(0, 30)
    : ids.filter(withData).sort(cmp).slice(0, 5);
  $("#rkH").textContent = q ? "Resultados" : "Barrios más críticos";
  $("#rk").innerHTML = lista.map(item).join("") || `<li style="padding:14px 2px;color:var(--mut)">${q ? "Ningún barrio con datos coincide." : "Todavía no hay barrios con " + MIN + " o más reportes. ¡Reportá y compartí el link!"}</li>`;
}
// gráficos de torta: estado de toda la ciudad en el período elegido
function donut(segs) {
  const tot = segs.reduce((s, x) => s + x.v, 0);
  let off = 25, out = "";
  for (const x of segs) {
    if (!x.v) continue;
    const len = (x.v / tot) * 100;
    out += `<circle cx="21" cy="21" r="15.915" fill="none" stroke="${x.c}" stroke-width="6" stroke-dasharray="${len} ${100 - len}" stroke-dashoffset="${off}"/>`;
    off -= len;
  }
  return `<svg viewBox="0 0 42 42" aria-hidden="true"><circle cx="21" cy="21" r="15.915" fill="none" stroke="var(--line)" stroke-width="6"/>${out}</svg>`;
}
function renderCharts(all) {
  const n = all.length;
  if (!n) { $("#charts").innerHTML = ""; return; }
  let luz0 = 0, agua0 = 0;
  const s = [0, 0, 0], porOp = new Map(OPS.map((o) => [o, { o, n: 0, sin: 0 }]));
  for (const r of all) {
    if (!r.luz) luz0++;
    if (!r.agua) agua0++;
    const nivel = lvl(r), op = porOp.get(r.operadora);
    s[nivel]++;
    if (op) { op.n++; if (nivel === 0) op.sin++; }
  }
  const ops = [...porOp.values()].filter((x) => x.n);
  const leg = (items) => items.map(([col, t, v]) => `<small><i style="background:${col}"></i>${t} ${pct(v / n)}</small>`).join("");
  const box = (title, segs, items) => `<div class="dn">${donut(segs)}<b>${title}</b>${leg(items)}</div>`;
  $("#charts").innerHTML =
    box("Luz", [{ v: luz0, c: COL.bad }, { v: n - luz0, c: COL.ok }], [[COL.bad, "Sin", luz0], [COL.ok, "Con", n - luz0]]) +
    box("Agua", [{ v: agua0, c: COL.bad }, { v: n - agua0, c: COL.ok }], [[COL.bad, "Sin", agua0], [COL.ok, "Con", n - agua0]]) +
    box("Señal", [{ v: s[0], c: COL.bad }, { v: s[1], c: COL.mid }, { v: s[2], c: COL.ok }], [[COL.bad, "Sin", s[0]], [COL.mid, "Va y viene", s[1]], [COL.ok, "Buena", s[2]]]) +
    (ops.length > 1 ? `<div class="opline">Sin señal: ${ops.filter((x) => x.n >= MIN).map((x) => `<span>${opDot(x.o)}${esc(x.o)} <b>${pct(x.sin / x.n)}</b></span>`).join(" · ")}</div>` : "");
}
/* ---------- evolución por hora (ciudad) ---------- */
let EVO = [], evoAt = 0;
async function loadEvo(force) {
  if (!force && Date.now() - evoAt < 10 * 60000) return renderEvo();
  try {
    if (DEMO) {
      const by = {};
      for (const r of Demo.all()) { const h = new Date(r.created_at); h.setMinutes(0, 0, 0); const k = h.toISOString(); const o = by[k] || (by[k] = { hora: k, reportes: 0, sin_luz: 0, sin_agua: 0 }); o.reportes++; if (!r.luz) o.sin_luz++; if (!r.agua) o.sin_agua++; }
      EVO = Object.values(by);
    } else {
      const { data, error } = await sb.from("evolucion").select("*").order("hora", { ascending: true });
      if (error) throw error; EVO = data || [];
    }
    evoAt = Date.now();
  } catch (e) { console.error(e); }
  renderEvo();
}
function evoSeries() {
  const H = 24, h0 = new Date(); h0.setMinutes(0, 0, 0);
  const by = {}; for (const e of EVO) by[new Date(e.hora).getTime()] = e;
  const out = [];
  for (let i = H - 1; i >= 0; i--) { const t = h0.getTime() - i * 3600e3, e = by[t]; out.push({ t, n: e ? e.reportes : 0, luz: e && e.reportes >= 5 ? e.sin_luz / e.reportes : null, agua: e && e.reportes >= 5 ? e.sin_agua / e.reportes : null }); }
  return out;
}
function renderEvo() {
  const el = $("#evo"); if (!el) return;
  const S = evoSeries(), have = S.filter((x) => x.luz != null);
  if (have.length < 2) { el.innerHTML = `<b>Evolución · últimas 24 h</b><p class="pe">El gráfico aparece cuando haya reportes en al menos 2 horas distintas.</p>`; return; }
  const W = 320, Hh = 120, px = (i) => 36 + (i / (S.length - 1)) * (W - 44), py = (v) => 8 + (1 - v) * (Hh - 26);
  const line = (k, col) => { let d = "", pen = false; S.forEach((x, i) => { if (x[k] == null) { pen = false; return; } d += (pen ? "L" : "M") + px(i).toFixed(1) + " " + py(x[k]).toFixed(1); pen = true; }); return `<path d="${d}" fill="none" stroke="${col}" stroke-width="2.4" stroke-linejoin="round" stroke-linecap="round"/>`; };
  const grid = [0, 0.5, 1].map((v) => `<line x1="36" x2="${W - 8}" y1="${py(v)}" y2="${py(v)}" stroke="var(--line)"/><text x="31" y="${py(v) + 4}" text-anchor="end" font-size="10" fill="var(--mut)">${v * 100}%</text>`).join("");
  const xl = S.map((x, i) => (i % 6 === 5 ? `<text x="${px(i)}" y="${Hh - 4}" text-anchor="middle" font-size="10" fill="var(--mut)">${new Date(x.t).getHours()}h</text>` : "")).join("");
  const last = have[have.length - 1], prev = have.length > 3 ? have[have.length - 4] : have[0];
  const dl = Math.round((last.luz - prev.luz) * 100);
  el.innerHTML = `<b>Evolución · últimas 24 h</b>
    <p class="pe" style="margin-top:2px">Reportes de la última hora sin luz: <b style="color:${COL.bad}">${pct(last.luz)}</b>${dl ? ` · <span style="color:${dl < 0 ? COL.ok : COL.bad}">${dl < 0 ? "▼" : "▲"} ${Math.abs(dl)} puntos en 3 h</span>` : ""}</p>
    <svg viewBox="0 0 ${W} ${Hh}" class="evos" role="img" aria-label="Porcentaje de reportes sin luz y sin agua por hora">${grid}${xl}${line("agua", "#2563eb")}${line("luz", COL.bad)}</svg>
    <small class="pcl"><i class="cd" style="background:${COL.bad}"></i>sin luz <i class="cd" style="background:#2563eb;margin-left:6px"></i>sin agua · % de los reportes de cada hora</small>`;
}

/* ---------- compartir resumen (texto para WhatsApp) ---------- */
function resumenTexto() {
  const all = current(), n = all.length;
  const now = new Date(), hh = String(now.getHours()).padStart(2, "0") + ":" + String(now.getMinutes()).padStart(2, "0");
  const sinLuz = n ? all.filter((r) => !r.luz).length / n : 0, sinAgua = n ? all.filter((r) => !r.agua).length / n : 0;
  const crit = FEATS.map((f) => f.properties.id).filter((id) => AGG[id] && AGG[id].n >= MIN).sort((a, b) => AGG[b].crit - AGG[a].crit).slice(0, 3).map((id) => nomB(BY_ID[id]));
  const S = evoSeries().filter((x) => x.luz != null);
  let tend = "";
  if (S.length >= 4) { const d = Math.round((S[S.length - 1].luz - S[S.length - 4].luz) * 100); if (d) tend = ` · tendencia 3 h: ${d < 0 ? "▼" : "▲"} ${Math.abs(d)} puntos`; }
  const vol = CAMBIOS.filter((c) => c.servicio === "luz" && c.cambio === "volvio" && Date.now() - new Date(c.created_at) < PROG_H * 3600e3).length;
  const arbC = arbolCells(), arb = arbC.length, arbG = arbC.filter((c) => c.max >= 3).length;
  return [`🚦 ${CIUDAD} · ${hh} h · ${fmt(n)} vecinos reportaron (${perShort()})`,
    `💡 Sin luz: ${pct(sinLuz)} de los vecinos${tend}`,
    `🚰 Sin agua: ${pct(sinAgua)}`,
    vol ? `✅ A ${fmt(vol)} vecinos les volvió la luz en las últimas ${PROG_H} h` : "",
    recupTxt(true) ? `💚 ${recupTxt(true)}` : "",
    crit.length ? `🔴 Más críticos: ${crit.join(", ")}` : "",
    arb ? `🌳 Árboles caídos en ${fmt(arb)} cuadras${arbG ? ` (${fmt(arbG)} cortan el paso o están sobre cables)` : ""}` : "",
    `Mirá y reportá: ${(C.SITIO_URL || location.origin).replace(/^https?:\/\//, "")}`].filter(Boolean).join("\n");
}
async function compartirResumen() {
  const t = resumenTexto();
  if (navigator.share) { try { await navigator.share({ text: t }); return; } catch (e) { if (e && e.name === "AbortError") return; } }
  window.open("https://wa.me/?text=" + encodeURIComponent(t), "_blank", "noopener");
}

/* ---------- árboles caídos (pregunta del reporte, agrupados por cuadra) ---------- */
function arbolPorBarrio(cells = arbolCells()) {
  const by = {};
  // solo puntos confirmados: 2 o más vecinos reportaron un árbol en la misma zona de ~100 m
  for (const c of cells) { if (!c.conf || !BY_ID[c.barrio_id]) continue; const o = by[c.barrio_id] || (by[c.barrio_id] = { id: c.barrio_id, cuadras: 0, graves: 0, cables: 0 }); o.cuadras++; if (c.max >= 3) o.graves++; if (c.max === 4) o.cables++; }
  return by;
}
function arbolCells(all = current()) {
  const cells = {};
  for (const r of all) {
    if (!(r.arbol > 0)) continue;
    const exacto = r.arbol_lat != null && r.arbol_lng != null;
    const la = exacto ? r.arbol_lat : r.lat, ln = exacto ? r.arbol_lng : r.lng;
    const k = la.toFixed(3) + "," + ln.toFixed(3);
    const bf = exacto ? barrioAt(la, ln) : null;
    const c = cells[k] || (cells[k] = { k, exacto: false, lat: exacto ? la : +la.toFixed(3), lng: exacto ? ln : +ln.toFixed(3), n: 0, lv: [0, 0, 0, 0, 0], max: 0, grave: 0, fotos: [], fotoT: {}, last: r.created_at, barrio_id: exacto ? (bf ? bf.properties.id : null) : r.barrio_id });
    if (exacto && !c.exacto) { c.exacto = true; c.lat = la; c.lng = ln; if (bf) c.barrio_id = bf.properties.id; }
    c.n++; c.lv[r.arbol]++; if (r.arbol > c.max) c.max = r.arbol; if (r.arbol >= 3) c.grave++;
    if (r.foto && !c.fotos.includes(r.foto)) { c.fotos.push(r.foto); c.fotoT[r.foto] = r.created_at; }
    if (r.created_at > c.last) c.last = r.created_at;
  }
  // confirmaciones de otros vecinos, posteriores al último reporte de la zona
  const byZ = {};
  for (const v of VARB) (byZ[v.zona] || (byZ[v.zona] = [])).push(v);
  const out = Object.values(cells);
  for (const c of out) {
    const tl = Date.parse(c.last), si = new Set(), le = new Set();
    let ultLev = 0;
    for (const v of byZ[c.k] || []) { const t = Date.parse(v.created_at); if (t <= tl) continue; (v.sigue ? si : le).add(v.device_id); if (!v.sigue) ultLev = Math.max(ultLev, t); }
    c.sigue = si.size; c.lev = le.size;
    c.levantado = c.lev >= 2 && c.lev > c.sigue;               // 2 vecinos distintos dicen que ya no está
    c.levReciente = c.levantado && Date.now() - ultLev < 24 * 3600e3; c.ultLev = ultLev;
    c.conf = !c.levantado && (c.n >= 2 || (c.n >= 1 && c.sigue >= 1));   // 2 reportes, o reporte + "sigue ahí"
  }
  return out;
}
let VARB = [], votosArbBusy = false, votosArbAt = 0;
async function loadVotosArb() {
  if (votosArbBusy || Date.now() - votosArbAt < 5 * 60000) return;
  votosArbBusy = true;
  try {
    const anteriores = VARB.length;
    const votos = await store.loadVotosArb();
    votosArbAt = Date.now();
    if (!votos.length && !VARB.length) return;
    // Conservar también los votos enviados mientras se descargaban los anteriores.
    VARB = votos.concat(VARB.slice(anteriores));
    renderArboles(); renderArbRes(); renderList();
  } catch (e) { console.error(e); }
  finally { votosArbBusy = false; }
}
const arbLayer = L.layerGroup();
let arbOn = false;
const TREE_SVG = '<svg width="16" height="16" viewBox="0 0 16 16" aria-hidden="true"><circle cx="8" cy="6" r="5" fill="#2f7d32"/><rect x="7" y="9" width="2" height="6" rx="1" fill="#6d4c2f"/></svg>';
const BOLT_SVG = '<svg width="10" height="10" viewBox="0 0 10 10" aria-hidden="true"><path d="M5.8 0 1.5 5.6h2.6L3.6 10 8.5 4.2H5.8z" fill="#fff"/></svg>';
const DEMO_FOTOS = {};
const fotoUrl = (p) => (DEMO ? DEMO_FOTOS[p] || "" : /^[0-9a-z/_.-]+$/.test(p || "") ? C.SUPABASE_URL + "/storage/v1/object/public/arboles/" + p : "");
const ARB_MK = {};
// Con el mapa alejado (zoom < 15) los árboles cercanos se agrupan en una burbuja con la cantidad
// y el color del más grave; al tocarla, el mapa se acerca. Menos marcadores = mapa más fluido.
const ARB_ZOOM = 15;
let ARB_POS = {}, limiteArb = null, zoomArb = null;
function renderArboles() {
  const abierto = Object.keys(ARB_MK).find((k) => ARB_MK[k].isPopupOpen());
  arbLayer.clearLayers(); for (const k in ARB_MK) delete ARB_MK[k];
  ARB_POS = {};
  if (!arbOn) return;
  // Dejar un margen para arrastrar sin crear miles de marcadores fuera de pantalla.
  limiteArb = map.getBounds().pad(0.4);
  zoomArb = map.getZoom();
  const yaVote = ls.get("sb_varb", {});
  const todas = arbolCells().filter((c) => !(c.levantado && !c.levReciente)); // levantado hace más de 24 h: no se muestra
  for (const c of todas) ARB_POS[c.k] = [c.lat, c.lng];
  const cells = [];
  if (zoomArb >= ARB_ZOOM) {
    for (const c of todas) if (limiteArb.contains(ARB_POS[c.k])) cells.push(c);
  } else {
    const z = zoomArb, G = 56, grupos = new Map();
    for (const c of todas) {
      if (c.levantado) continue; // los levantados se ven solo de cerca
      const pt = map.project([c.lat, c.lng], z), key = Math.floor(pt.x / G) + ":" + Math.floor(pt.y / G);
      (grupos.get(key) || grupos.set(key, []).get(key)).push(c);
    }
    for (const g of grupos.values()) {
      if (!g.some((c) => limiteArb.contains(ARB_POS[c.k]))) continue;
      if (g.length === 1) { cells.push(g[0]); continue; }
      const max = Math.max(...g.map((c) => c.max)), sz = g.length < 10 ? 34 : g.length < 100 ? 42 : 50;
      const lat = g.reduce((a, c) => a + c.lat, 0) / g.length, lng = g.reduce((a, c) => a + c.lng, 0) / g.length;
      L.marker([lat, lng], { zIndexOffset: 1000 + max * 100, keyboard: true, title: g.length + " árboles caídos: tocá para acercar",
        icon: L.divIcon({ className: "", html: `<div class="arb-g" style="width:${sz}px;height:${sz}px;border-color:${ARB_COL[max]}">${g.length}</div>`, iconSize: [sz, sz], iconAnchor: [sz / 2, sz / 2] }) })
        .on("click", () => map.fitBounds(L.latLngBounds(g.map((c) => [c.lat, c.lng])).pad(0.4), { maxZoom: ARB_ZOOM + 1, paddingTopLeft: [10, TOPPAD] }))
        .addTo(arbLayer);
    }
  }
  for (const c of cells.sort((a, b) => a.max - b.max)) {
    const f = BY_ID[c.barrio_id];
    const det = [4, 3, 2, 1].filter((v) => c.lv[v]).map((v) => `${c.lv[v]} ${ARB[v].toLowerCase()}`).join(" · ");
    const fotos = c.fotos.slice(-3).map(fotoUrl).filter(Boolean).map((u) => `<a href="${esc(u)}" target="_blank" rel="noopener"><img src="${esc(u)}" alt="Foto del árbol caído" loading="lazy"></a>`).join("");
    const votos = c.sigue || c.lev ? `<div class="m" style="margin-top:4px">${c.sigue ? `${c.sigue} vecino${c.sigue > 1 ? "s" : ""} confirm${c.sigue > 1 ? "an" : "a"} que sigue ahí` : ""}${c.sigue && c.lev ? " · " : ""}${c.lev ? `${c.lev} dice${c.lev > 1 ? "n" : ""} que ya lo levantaron` : ""}</div>` : "";
    const yv = yaVote[c.k] && Date.now() - yaVote[c.k] < 6 * 3600e3;
    const botones = yv ? `<div class="m arbv-ok">Gracias, ya marcaste este árbol.</div>` : `<div class="arbv"><button data-av="1" data-z="${esc(c.k)}">Sigue ahí</button><button data-av="0" data-z="${esc(c.k)}">Ya lo levantaron</button></div>`;
    ARB_MK[c.k] = L.marker([c.lat, c.lng], { zIndexOffset: c.levantado ? -100 : c.max * 100, icon: L.divIcon({ className: "", html: c.levantado
        ? `<div class="arb-m lev">${TREE_SVG}<i class="chk">✓</i></div>`
        : `<div class="arb-m" style="border-color:${ARB_COL[c.max]}">${TREE_SVG}${c.max === 4 ? `<i class="bolt">${BOLT_SVG}</i>` : ""}${c.n > 1 ? `<b>${c.n}</b>` : ""}</div>`, iconSize: [30, 30], iconAnchor: [15, 15] }) })
      .bindPopup(c.levantado
        ? `<div class="pp"><h3 style="color:#1f9d55">✓ Árbol levantado</h3><div class="m">${f ? esc(nomB(f)) : CIUDAD}</div><div>${c.lev} vecinos confirmaron que ya no está. ¡Buena noticia!</div>${votos}${yv ? "" : `<div class="arbv"><button data-av="1" data-z="${esc(c.k)}">Sigue ahí</button></div>`}</div>`
        : `<div class="pp"><h3>Árbol caído · <span style="color:${ARB_COL[c.max]}">${esc(ARB[c.max].toLowerCase())}</span></h3><div class="m">${f ? esc(nomB(f)) : CIUDAD} · último reporte ${ago(c.last)}</div>
        <div>Reportado por ${c.n} vecino${c.n > 1 ? "s" : ""}: ${esc(det)}.</div>${votos}${botones}
        ${fotos ? `<div class="pfotos">${fotos}</div>` : ""}
        <div class="m" style="margin-top:6px">${c.exacto ? "Ubicación marcada por un vecino." : "Ubicación aproximada (cuadra)."}</div></div>`, { maxWidth: 280, autoPanPaddingTopLeft: [10, TOPPAD] }).addTo(arbLayer);
  }
  if (abierto && ARB_MK[abierto] && map.getBounds().contains(ARB_POS[abierto])) ARB_MK[abierto].openPopup();
}
document.addEventListener("click", async (e) => {
  const b = e.target.closest("[data-av]"); if (!b) return;
  const z = b.dataset.z, sigue = b.dataset.av === "1";
  b.closest(".arbv").querySelectorAll("button").forEach((x) => (x.disabled = true));
  try {
    const row = await store.insertVotoArb({ device_id: deviceId, zona: z, sigue });
    VARB.push({ ...row, device_id: deviceId });
    const yv = ls.get("sb_varb", {}); yv[z] = Date.now(); ls.set("sb_varb", yv);
    map.closePopup(); renderArboles(); renderArbRes(); renderList();
    setTimeout(() => { const m = ARB_MK[z]; if (m) m.openPopup(); }, 150);
  } catch (x) {
    const box = b.closest(".arbv"); box.querySelectorAll("button").forEach((y) => (y.disabled = false));
    box.insertAdjacentHTML("afterend", `<div class="m" style="color:#d7263d">${esc(x.message || "No se pudo guardar.")}</div>`);
  }
});
function setArb(on) {
  arbOn = on; arbOn ? arbLayer.addTo(map) : arbLayer.remove();
  if (arbOn) loadVotosArb();
  const ch = $("#arbChip"); if (ch) ch.setAttribute("aria-pressed", arbOn);
  renderArboles(); renderArbRes(); renderMap(false); saveCapas();
}
function renderArbRes(cells) {
  const el = $("#arbRes"); if (!el || !ARBOL_ON) { if (el) el.hidden = true; return; }
  if (el.parentElement.hidden) return;
  const todas = cells || arbolCells(), cs = todas.filter((c) => c.conf), levOk = todas.filter((c) => c.levReciente).length, cnt = (v) => cs.filter((c) => c.max === v).length;
  const lev = CAMBIOS.filter((c) => c.servicio === "arbol" && Date.now() - new Date(c.created_at) < view.hours * 3600e3).length;
  el.hidden = false;
  const top = Object.values(arbolPorBarrio(todas)).sort((a, b) => b.graves - a.graves || b.cuadras - a.cuadras).slice(0, 8);
  const rank = top.length ? `<table class="arbt"><thead><tr><th>Barrio</th><th>Confirmados</th><th>Urgentes*</th></tr></thead><tbody>${top.map((o) => `<tr data-id="${esc(o.id)}"><td>${esc(nomB(BY_ID[o.id]))}</td><td>${o.cuadras}</td><td style="color:${o.graves ? COL.bad : "inherit"}">${o.graves}</td></tr>`).join("")}</tbody></table><small class="pcl">Confirmados: puntos de ~100 m con 2 reportes, o 1 reporte y otro vecino que confirmó que sigue ahí. *Cortan todo el paso o están sobre cables. Tocá un barrio para verlo en el mapa.</small>` : "";
  const fotos = todas.flatMap((c) => c.fotos.map((f) => ({ f, t: c.fotoT[f] || c.last, c }))).sort((a, b) => (a.t < b.t ? 1 : -1)).slice(0, 8)
    .map((x) => ({ ...x, u: fotoUrl(x.f) })).filter((x) => x.u);
  const gal = fotos.length ? `<div class="gal-h">Fotos recientes</div><div class="gal">${fotos.map((x) => `<button data-k="${esc(x.c.k)}" style="border-color:${ARB_COL[x.c.max]}" aria-label="Ver árbol en el mapa"><img src="${esc(x.u)}" alt="Árbol caído" loading="lazy"></button>`).join("")}</div>` : "";
  el.innerHTML = `<b>Árboles caídos · ${perTxt()}</b><p class="pe">${STATS && STATS.arb_conf != null ? `En toda la ciudad hay <b>${fmt(STATS.arb_conf)}</b> puntos con árboles caídos confirmados por 2 o más vecinos (<a href="informe.html" target="_blank" rel="noopener">informe en vivo</a>). ` : ""}${cs.length ? `En ${perTxt()}: <b>${fmt(cs.length)}</b> puntos confirmados, <b style="color:${COL.bad}">${fmt(cnt(4))}</b> sobre cables, <b style="color:${COL.bad}">${fmt(cnt(3))}</b> cortan el paso, <b>${fmt(cnt(2))}</b> ocupan un carril y <b>${fmt(cnt(1))}</b> en la vereda.` : `En ${perTxt()} todavía no hay puntos confirmados por 2 o más vecinos.`}${todas.length > cs.length + levOk ? ` En el mapa se ven también ${fmt(todas.length - cs.length - levOk)} puntos con un solo reporte.` : ""}${levOk ? ` <span style="color:${COL.ok}">✓ ${fmt(levOk)} levantados según los vecinos</span>.` : ""} <button class="lk" id="arbVer">${arbOn ? "Ocultar del mapa" : "Ver en el mapa"}</button></p>${rank}${gal}`;
}
document.addEventListener("click", (e) => {
  if (e.target.closest("#arbVer")) { setArb(!arbOn); if (arbOn) closeSheets(); }
  if (e.target.closest("#arbChip")) setArb(!arbOn);
  const tr = e.target.closest(".arbt tr[data-id]");
  if (tr) { closeSheets(); setArb(true); const l = layer.getLayers().find((x) => x.feature.properties.id === tr.dataset.id); if (l) map.fitBounds(l.getBounds(), { paddingTopLeft: [20, TOPPAD], paddingBottomRight: [20, 100], maxZoom: 16 }); }
  const g = e.target.closest(".gal button[data-k]");
  if (g) { closeSheets(); setArb(true); const pos = ARB_POS[g.dataset.k]; if (pos) { map.setView(pos, 17); setTimeout(() => { const m = ARB_MK[g.dataset.k]; if (m) m.openPopup(); }, 450); } }
  if (e.target.closest("#shareRes")) compartirResumen();
});

// recuperación (parche 16): de los que reportaron sin luz y volvieron a actualizar, cuántos ya tienen luz
const PROG_H = 6;
function recupTxt(corto) {
  const r = STATS && STATS.recup, hay = r && r.actualizaron >= 30 && r.recuperaron;
  const p = hay ? r.recuperaron / r.actualizaron : 0, de10 = Math.round(p * 10);
  const cuanto = de10 >= 1 ? `${de10} de cada 10` : `${Math.round(p * 100)}%`;
  if (corto) return hay ? `${cuanto} vecinos que actualizaron su reporte ya recuperaron la luz (${fmt(r.recuperaron)} hogares)` : "";
  // el pedido de actualizar va siempre: es lo que hace que el mapa se pinte de verde
  return `<div class="rcp">${hay ? `<b>${cuanto}</b> vecinos que actualizaron su reporte ya recuperaron la luz<small>${fmt(r.recuperaron)} hogares en total. Si te volvió, actualizá: así tu barrio se pinta de verde.</small>` : `Si te volvió la luz, actualizá tu reporte: así tu barrio se pinta de verde.`}
    <div class="cta"><button id="rcpYo">Actualizar mi reporte</button><button class="g" id="rcpVec">Pedir a vecinos que actualicen</button></div></div>`;
}
document.addEventListener("click", async (e) => {
  if (e.target.closest("#rcpYo")) { closeSheets(); $("#openReport").click(); }
  if (e.target.closest("#rcpVec")) {
    const url = shareUrl || location.href, text = C.TEXTO_ACTUALIZAR || C.TEXTO_COMPARTIR || "";
    if (navigator.share) { try { await navigator.share({ text, url }); return; } catch (err) { if (err && err.name === "AbortError") return; } }
    window.open("https://wa.me/?text=" + encodeURIComponent(text + " " + url), "_blank", "noopener");
  }
});
function renderProgreso(cells) {
  const el = $("#prog"); if (!el) return;
  const cut = Date.now() - PROG_H * 3600e3, per = `las últimas ${PROG_H} h`;
  const rec = CAMBIOS.filter((c) => new Date(c.created_at).getTime() >= cut);
  const n = (sv, cb) => rec.filter((c) => c.servicio === sv && c.cambio === cb).length;
  const arbVot = cells.filter((c) => c.levantado && c.ultLev >= cut).length;
  const luzV = n("luz", "volvio"), aguaV = n("agua", "volvio"), senV = n("senal", "mejoro"), arbL = n("arbol", "levantado") + arbVot, luzC = n("luz", "se_corto");
  if (!luzV && !aguaV && !senV && !arbL) {
    el.innerHTML = `<b>Buenas noticias</b>${recupTxt()}<p class="pe">En ${per} todavía no hay cambios positivos. Cuando vuelva la luz o el agua, actualizá tu reporte: así se ve el progreso.</p>`; return;
  }
  const net = {};
  for (const c of rec) if (c.servicio === "luz" && BY_ID[c.barrio_id]) net[c.barrio_id] = (net[c.barrio_id] || 0) + (c.cambio === "volvio" ? 1 : -1);
  const top = Object.entries(net).filter(([, v]) => v > 0).sort((a, b) => b[1] - a[1]).slice(0, 2);
  const otros = [aguaV && `▲ ${fmt(aguaV)} el agua`, senV && `▲ ${fmt(senV)} la señal`, arbL && `${fmt(arbL)} árbol${arbL > 1 ? "es" : ""} levantado${arbL > 1 ? "s" : ""}`].filter(Boolean);
  el.innerHTML = `<b>Buenas noticias</b>${recupTxt()}
    <small class="bnp">En ${per}</small>
    <div class="bn"><span>▲ ${fmt(luzV)}</span> hogar${luzV === 1 ? "" : "es"} recuperaron la luz</div>
    ${otros.length ? `<div class="bn2">${otros.join(" · ")}</div>` : ""}
    ${top.length ? `<div class="ptop">Barrios que más mejoran: ${top.map(([id, v]) => `<button data-id="${esc(id)}">${esc(nomB(BY_ID[id]))} <b>+${v}</b></button>`).join("")}</div>` : ""}
    ${luzC ? `<small class="pcl">En el mismo período, ${fmt(luzC)} hogar${luzC === 1 ? "" : "es"} volvieron a perder la luz.</small>` : ""}`;
}
$("#prog").addEventListener("click", onPickBarrio);
$("#sort").addEventListener("change", (e) => { view.sort = e.target.value; renderList(); });
$("#colF").addEventListener("click", (e) => {
  const b = e.target.closest("[data-c]"); if (!b) return;
  view.col = b.dataset.c; $$("#colF [data-c]").forEach((x) => x.setAttribute("aria-pressed", x === b)); renderList();
});
// compartir: menú nativo del celular; si no hay, WhatsApp
$("#shareTop").addEventListener("click", async () => {
  const url = shareUrl || location.href, text = C.TEXTO_COMPARTIR || "";
  if (navigator.share) { try { await navigator.share({ title: document.title, text, url }); return; } catch (e) { if (e && e.name === "AbortError") return; } }
  window.open("https://wa.me/?text=" + encodeURIComponent(text + " " + url), "_blank", "noopener");
});
function renderStatsBox() {
  if (!STATS) return;
  $("#statsAll").textContent = `En total: ${fmt(STATS.vecinos)} vecinos reportaron y actualizaron ${fmt(Math.max(0, STATS.reportes - STATS.vecinos))} veces.` ;
}
function onPickBarrio(e) {
  const b = e.target.closest("button[data-id]"); if (!b) return;
  const f = BY_ID[b.dataset.id];
  closeSheets();
  const l = layer.getLayers().find((x) => x.feature === f);
  map.fitBounds(l.getBounds(), { paddingTopLeft: [20, 140], paddingBottomRight: [20, 100], maxZoom: 15 });
  setTimeout(() => openPopup(f), 350);
}
$("#rk").addEventListener("click", onPickBarrio);
$("#rkNd").addEventListener("click", onPickBarrio);
$("#q").addEventListener("input", renderRanking);

let rt = null;
function scheduleRender() { clearTimeout(rt); rt = setTimeout(render, 250); }
function render(actualizarArboles = true) {
  const all = current();
  AGG = aggregate(all);
  renderMap();
  if (arbOn && actualizarArboles) renderArboles();
  renderList(false, all); renderLive();
  clearTimeout(nudgeT); nudgeT = setTimeout(() => { try { nudgeCheck(); } catch (e) {} }, 4000);
}
let nudgeT = null;

/* ---------- filtros ---------- */
$("#ops").innerHTML = ['<button class="chip sm" data-op="" aria-pressed="true">Todas</button>', ...OPS.map((o) => `<button class="chip sm" data-op="${esc(o)}" aria-pressed="false">${opDot(o)}${esc(o)}</button>`)].join("");
$$("[data-mode]").forEach((b) => b.addEventListener("click", () => {
  view.mode = b.dataset.mode;
  $$("[data-mode]").forEach((x) => x.setAttribute("aria-pressed", x === b));
  $("#ops").classList.toggle("show", view.mode === "senal");
  if (view.mode !== "senal") view.op = "";
  if (view.mode === "asist") { AST = null; loadAsistencia(); }
  $$("[data-op]").forEach((x) => x.setAttribute("aria-pressed", x.dataset.op === view.op));
  render(false);
}));
$("#ops").addEventListener("click", (e) => {
  const b = e.target.closest("[data-op]"); if (!b) return;
  view.op = b.dataset.op;
  $$("[data-op]").forEach((x) => x.setAttribute("aria-pressed", x === b));
  render(false);
});
$("#win").addEventListener("change", (e) => {
  view.hours = parseFloat(e.target.value) || 2;
  // si se pide un período más largo que lo descargado, se trae lo que falta
  if (!DEMO && view.hours > loadedH) load();
  render();
});
$("#ptsBtn").setAttribute("aria-pressed", view.pts);
$("#barBtn").setAttribute("aria-pressed", view.bar);
$("#ptsBtn").addEventListener("click", (e) => {
  view.pts = !view.pts; e.currentTarget.setAttribute("aria-pressed", view.pts);
  renderPuntos(view.pts ? current() : []); renderLegend(); saveCapas();
});
$("#barBtn").addEventListener("click", (e) => {
  view.bar = !view.bar; e.currentTarget.setAttribute("aria-pressed", view.bar); renderMap(false); saveCapas();
});

/* ---------- layout: separar el mapa de la barra superior ---------- */
var TOPPAD = 180;
function layout() {
  const h = $("#top").offsetHeight;
  $("#chrome").style.top = h + "px";
  const top = h + $("#chrome").offsetHeight;
  $("#legend").style.top = top + 10 + "px";
  TOPPAD = top + 12;
  const zc = document.querySelector(".leaflet-top.leaflet-right"); if (zc) zc.style.top = top + "px";
  return top;
}
addEventListener("resize", layout);
const layoutObs = new ResizeObserver(() => layout());
layoutObs.observe($("#top")); layoutObs.observe($("#chrome"));

/* ---------- hojas (sheets) ---------- */
function openSheet(id) {
  closeSheets(true);
  $(id).classList.add("show"); $("#scrim").classList.add("show");
  setTimeout(() => $(id).querySelector(".x").focus({ preventScroll: true }), 260);
}
function closeSheets(keepScrim) {
  $$(".sheet").forEach((s) => s.classList.remove("show"));
  if (!keepScrim) $("#scrim").classList.remove("show");
}
$("#scrim").addEventListener("click", () => closeSheets());
$$("[data-close]").forEach((b) => b.addEventListener("click", () => closeSheets()));
addEventListener("keydown", (e) => { if (e.key === "Escape") closeSheets(); });
$("#openList").addEventListener("click", () => { verTodos = false; renderList(true); openSheet("#sheetList"); loadCambios(); });
$("#openReport").addEventListener("click", () => { resetForm(); openSheet("#sheetReport"); });

/* ---------- formulario de reporte ---------- */
if (UBIC_ON) { const sp = document.querySelector("#qArbol > span"); if (sp) sp.textContent = "¿Hay un árbol caído en tu cuadra o viste uno cerca?"; }
if (ARBOL_ON) { document.getElementById("ptsBtn").insertAdjacentHTML("afterend", '<button class="capa" id="arbChip" aria-pressed="false">Árboles</button>'); }
if (ARBOL_ON && CAPAS.arb === true) setTimeout(() => setArb(true), 0);
if (!ARBOL_ON) { const q = document.getElementById("qArbol"); if (q) q.remove(); const d = document.querySelector('[data-dl="arboles-csv"]'); if (d) d.remove(); }
const form = { lat: null, lng: null, barrio: null, luz: null, agua: null, nivel: null, operadora: null, desde: null, desdeFecha: "", arbol: null, aLat: null, aLng: null };
$("#desdeSel").innerHTML = DESDE.map((d) => `<button data-d="${d.k}" aria-pressed="false">${esc(d.t)}</button>`).join("");
$("#desdeSel").addEventListener("click", (e) => { const b = e.target.closest("button"); if (!b) return; form.desde = form.desde === b.dataset.d ? null : b.dataset.d; paintForm(); });
$("#desdeFecha").addEventListener("change", (e) => { form.desdeFecha = e.target.value || ""; paintForm(); });
$("#opsel").innerHTML = OPS.map((o) => `<button data-o="${esc(o)}" aria-pressed="false" style="--opc:${OPC[o] || "var(--acc)"}">${opDot(o)}${esc(o)}</button>`).join("");
function resetForm() {
  $("#formWrap").hidden = false; $("#doneWrap").hidden = true; $("#err").textContent = ""; $("#qmsg").textContent = "";
  const mine0 = ls.get("sb_mine", null), rej = ls.get("sb_rechazado", null);
  renderQuick(mine0);
  const mine = rej && rej.row ? rej.row : mine0;
  form.desde = !mine || mine.luz ? null : mine.recorte ? "recorte" : null;
  form.desdeFecha = mine && !mine.luz && mine.sin_luz_desde ? isoDia(mine.sin_luz_desde) : "";
  if (rej && rej.row) $("#nota").value = rej.row.nota || "";
  if (mine) {
    $("#prev").textContent = rej && rej.row
      ? "Tu reporte de " + ago(new Date(rej.t).toISOString()) + " no se pudo enviar. Cargamos esas respuestas: revisalas y volvé a enviarlo."
      : "Tu último reporte fue " + ago(mine.created_at) + ". Cargamos tus respuestas; cambiá lo que sea distinto.";
    Object.assign(form, { lat: mine.lat, lng: mine.lng, luz: mine.luz, agua: mine.agua, nivel: lvl(mine), operadora: OPS.includes(mine.operadora) ? mine.operadora : null, arbol: mine.arbol == null ? null : mine.arbol, aLat: mine.arbol_lat || null, aLng: mine.arbol_lng || null });
    form.barrio = barrioAt(mine.lat, mine.lng);
  } else $("#prev").textContent = "";
  paintForm();
}
function paintForm() {
  $$(".yn").forEach((g) => g.querySelectorAll("button").forEach((b) => b.setAttribute("aria-pressed", form[g.dataset.q] != null && +b.dataset.v === +form[g.dataset.q])));
  $$("#opsel button").forEach((b) => b.setAttribute("aria-pressed", b.dataset.o === form.operadora));
  $("#desde").hidden = form.luz !== false;
  const dF = $("#desdeFecha");
  if (dF) { dF.max = isoDia(new Date().toISOString()); if (dF.value !== form.desdeFecha) dF.value = form.desdeFecha || ""; }
  const fb = $("#fotoBox"); if (fb) fb.hidden = !(form.arbol > 0);
  const ub = $("#arbUbic");
  if (ub) {
    ub.hidden = !(form.arbol > 0);
    const otro = form.aLat != null;
    $$("#arbUbic [data-u]").forEach((b) => b.setAttribute("aria-pressed", (b.dataset.u === "otro") === otro));
    const f = otro ? barrioAt(form.aLat, form.aLng) : null;
    $("#arbUbicTxt").textContent = otro ? "Árbol marcado" + (f ? " en " + nomB(f) : "") + ". Tocá «En otro lugar» para moverlo." : "Se ubica en tu cuadra.";
  }
  $$("#desdeSel button").forEach((b) => b.setAttribute("aria-pressed", b.dataset.d === form.desde));
  if (form.lat != null) {
    $("#locTxt").innerHTML = form.barrio
      ? `Barrio <b>${esc(nomB(form.barrio))}</b><small>Ubicación marcada. Podés cambiarla.</small>`
      : `Fuera de las ciudades del mapa<small>Se muestra como punto, no suma a un barrio.</small>`;
    $("#locBox").style.outline = "2px solid " + COL.ok;
  } else {
    $("#locTxt").innerHTML = "¿Dónde estás?<small>Necesitamos tu ubicación aproximada (se redondea a ~100 m)</small>";
    $("#locBox").style.outline = "none";
  }
  $("#cnt").textContent = $("#nota").value.length;
}
$$(".yn").forEach((g) => g.addEventListener("click", (e) => {
  const b = e.target.closest("button"); if (!b) return;
  const q = g.dataset.q;
  if (q === "arbol") form.arbol = form.arbol === +b.dataset.v ? null : +b.dataset.v; // opcional: tocar de nuevo lo desmarca
  else form[q] = q === "nivel" ? +b.dataset.v : b.dataset.v === "1";
  paintForm();
}));
$("#opsel").addEventListener("click", (e) => {
  const b = e.target.closest("button"); if (!b) return;
  form.operadora = b.dataset.o; paintForm();
});
$("#nota").addEventListener("input", paintForm);

// selección de ubicación con pin al centro del mapa
let picking = false;
const PICK_ARBOL_LOC = { sheet: "#sheetReport", done: (c) => { form.aLat = c.lat; form.aLng = c.lng; paintForm(); } };
const PICK_REPORT = { sheet: "#sheetReport", done: (c, b) => { form.lat = c.lat; form.lng = c.lng; form.barrio = b || barrioAt(c.lat, c.lng); paintForm(); } };
let pickTarget = PICK_REPORT;
function startPick(lat, lng, msg, target) {
  picking = true; pickTarget = target || PICK_REPORT;
  closeSheets();
  if (lat != null) map.setView([lat, lng], 16); else if (map.getZoom() < 14) map.setZoom(14);
  $("#pin").classList.add("show"); $("#pinbar").classList.add("show");
  $(".dock").style.display = "none";
  $("#pinTxt").textContent = msg || "Mové el mapa hasta que el pin quede sobre tu casa.";
  updatePinTxt();
}
function updatePinTxt() {
  if (!picking) return;
  const c = pinLatLng(), z = zonaDe(c.lat, c.lng);
  $("#pinOk").textContent = !z ? "Fuera de las zonas del mapa"
    : z.dentro ? "Confirmar: " + nomB(z.f)
      : "Confirmar: " + nomB(z.f) + " (+" + z.d + " m)";
}
function pinLatLng() {
  const r = $("#map").getBoundingClientRect();
  return map.containerPointToLatLng([innerWidth / 2 - r.left, innerHeight / 2 - r.top]);
}
function endPick() {
  picking = false;
  $("#pin").classList.remove("show"); $("#pinbar").classList.remove("show");
  $(".dock").style.display = "";
  openSheet(pickTarget.sheet);
}
map.on("move", updatePinTxt);
$("#pinOk").addEventListener("click", () => {
  const c = pinLatLng();
  const z = zonaDe(c.lat, c.lng);
  if (!z) { $("#pinTxt").textContent = "Ese punto está fuera de las zonas del mapa. Mové el mapa."; return; }
  const t = pickTarget; endPick(); t.done(c, z.f);
});
$("#pinCancel").addEventListener("click", endPick);
if (UBIC_ON) {
  $("#arbUbic").addEventListener("click", (e) => {
    const b = e.target.closest("[data-u]"); if (!b) return;
    if (b.dataset.u === "mia") { form.aLat = form.aLng = null; paintForm(); return; }
    startPick(form.aLat != null ? form.aLat : form.lat, form.aLat != null ? form.aLng : form.lng, "Mové el mapa hasta que el pin quede sobre el árbol caído y confirmá.", PICK_ARBOL_LOC);
  });
} else { const u = document.getElementById("arbUbic"); if (u) u.remove(); }
$("#pickBtn").addEventListener("click", () => startPick(form.lat, form.lng, null, PICK_REPORT));
// GPS con plan B: si falla, no da permiso o tarda, abre «marcar en el mapa» con un aviso visible
function gpsPick(btn, target, okMsg) {
  const label = btn.textContent;
  let done = false;
  const fail = (why) => {
    if (done) return; done = true;
    btn.disabled = false; btn.textContent = label;
    startPick(null, null, why + " Mové el mapa hasta que el pin quede en el lugar y confirmá.", target);
  };
  if (!navigator.geolocation) return fail("Tu teléfono no permite usar el GPS acá.");
  btn.disabled = true; btn.textContent = "Buscando…";
  const watchdog = setTimeout(() => fail("El GPS está tardando."), 12000);
  try {
    navigator.geolocation.getCurrentPosition((p) => {
      if (done) return; done = true; clearTimeout(watchdog);
      btn.disabled = false; btn.textContent = label;
      startPick(p.coords.latitude, p.coords.longitude, okMsg + " (±" + Math.round(p.coords.accuracy) + " m). Ajustá el pin si hace falta.", target);
    }, (er) => { clearTimeout(watchdog); fail(er.code === 1 ? "No se pudo usar el GPS (permiso de ubicación desactivado)." : "No pudimos obtener tu ubicación."); },
    { enableHighAccuracy: true, timeout: 11000, maximumAge: 120000 });
  } catch (e) { clearTimeout(watchdog); fail("No se pudo usar el GPS."); }
}
$("#gpsBtn").addEventListener("click", () => gpsPick($("#gpsBtn"), PICK_REPORT, "Te encontramos"));

$("#sendBtn").addEventListener("click", async () => {
  const err = $("#err");
  if (form.lat == null) return (err.textContent = "Falta tu ubicación: usá el GPS o marcala en el mapa.");
  if (form.luz == null || form.agua == null || form.nivel == null) return (err.textContent = "Respondé las tres preguntas: luz, agua y señal.");
  if (!form.operadora) return (err.textContent = "Elegí tu operadora de celular.");
  if (ARBOL_ON && form.arbol == null) return (err.textContent = "Contanos si hay un árbol caído en tu cuadra.");
  err.textContent = "";
  const b = $("#sendBtn"); b.disabled = true; b.textContent = "Enviando…";
  let fotoPath = null, fotoFail = false;
  if (FOTO_ON && form.foto && form.arbol > 0) { b.textContent = "Subiendo foto…"; try { fotoPath = await subirFoto(form.foto); } catch (e) { console.error(e); fotoFail = true; } }
  const row = {
    device_id: deviceId,
    lat: Math.round(form.lat * 1000) / 1000, lng: Math.round(form.lng * 1000) / 1000,
    barrio_id: form.barrio ? form.barrio.properties.id : null,
    luz: form.luz, agua: form.agua, senal: form.nivel > 0, senal_nivel: form.nivel, operadora: form.operadora,
    sin_luz_desde: !form.luz && form.desdeFecha ? fechaLocalIso(form.desdeFecha) : null,
    ...(ARBOL_ON ? { arbol: form.arbol } : {}),
    ...(UBIC_ON ? (form.arbol > 0 && form.aLat != null ? { arbol_lat: Math.round(form.aLat * 1e4) / 1e4, arbol_lng: Math.round(form.aLng * 1e4) / 1e4 } : { arbol_lat: null, arbol_lng: null }) : {}),
    ...(FOTO_ON && form.arbol > 0 ? { foto: fotoPath || (ls.get("sb_mine", null) || {}).foto || null } : {}),
    recorte: !form.luz && form.desde === "recorte",
    nota: $("#nota").value.trim().slice(0, 140) || null
  };
  if (ls.get("sb_foto_pend", null) != null && (fotoPath || !(form.arbol > 0))) { fotoDB.del(); ls.set("sb_foto_pend", null); }
  try {
    const st = await submit(row);
    let fotoGuardada = false;
    if (fotoFail && st !== "sent") { fotoGuardada = await fotoDB.set(form.foto); if (fotoGuardada) ls.set("sb_foto_pend", 0); }
    $("#nota").value = ""; clearFoto(); showDone(st); renderEnvio();
    if (fotoFail) $("#doneWrap p").textContent += st === "sent" ? " (La foto no se pudo subir, pero el reporte sí.)"
      : fotoGuardada ? " La foto también quedó guardada y se sube junto con el reporte." : " La foto no se pudo guardar en el teléfono; el reporte sí.";
  } catch (e) {
    err.textContent = e.message || "No se pudo enviar.";
  } finally { b.disabled = false; b.textContent = "Enviar reporte"; }
});
// Envío con cola: respeta 1 reporte por minuto y guarda si no hay señal. Devuelve "sent" | "wait" | "offline".
const GAP = 62000;
function applyLocal(row) {
  const local = { ...row, created_at: new Date().toISOString() };
  trackChange(reports.get(deviceId), local);
  ls.set("sb_mine", local); upsert(local); render();
}
// Estados de envío y reporte rechazado recuperable: ideas de @mkipp77-lab (PR #8).
const NO_GUARDA = "No hay conexión y tu teléfono no permitió guardarlo. No cierres esta página: tus respuestas siguen acá, probá de nuevo en un rato.";
function encolar(row) { if (!ls.set("sb_pending", row)) { const e = new Error(NO_GUARDA); e.noGuarda = true; throw e; } }
async function submit(row) {
  ls.set("sb_rechazado", null);
  const since = Date.now() - ls.get("sb_last", 0);
  if (since < GAP) { encolar(row); applyLocal(row); schedule(GAP - since); renderEnvio(); return "wait"; }
  try {
    const saved = await store.insert(row);
    ls.set("sb_last", Date.now()); ls.set("sb_pending", null);
    trackChange(reports.get(deviceId), saved);
    ls.set("sb_mine", saved); upsert(saved); render(); loadStats();
    return "sent";
  } catch (e) {
    if (e.offline) { encolar(row); applyLocal(row); schedule(30000); renderEnvio(); return "offline"; }
    if (e.cooldown) { ls.set("sb_last", Date.now()); encolar(row); applyLocal(row); schedule(GAP); renderEnvio(); return "wait"; }
    throw e;
  }
}
let tmr = null;
function schedule(ms) { clearTimeout(tmr); tmr = setTimeout(retryPending, ms + 500); }
let retrying = false;
async function retryPending() {
  const p = ls.get("sb_pending", null);
  if (!p || retrying) return;
  retrying = true;
  try {
    const fp = ls.get("sb_foto_pend", null);
    if (fp != null) {
      const blob = FOTO_ON && p.arbol > 0 ? await fotoDB.get() : null;
      if (!blob) { ls.set("sb_foto_pend", null); fotoDB.del(); }
      else {
        try { p.foto = await subirFoto(blob); ls.set("sb_pending", p); ls.set("sb_foto_pend", null); fotoDB.del(); }
        catch (e) {
          const n = navigator.onLine ? fp + 1 : fp;
          if (!navigator.onLine || n < 3) { ls.set("sb_foto_pend", n); schedule(30000); return; } // esperar señal
          ls.set("sb_foto_pend", null); fotoDB.del(); // 3 intentos con red: mandar el reporte sin foto para no trabarlo
        }
      }
    }
    const st = await submit(p);
    if (st === "sent") { $("#liveTxt").textContent = "Tu reporte pendiente ya se envió."; $("#qmsg").textContent = "Enviado."; setTimeout(renderLive, 4000); }
  } catch (e) {
    // rechazado por el servidor: no insistir solo, pero guardar las respuestas para revisarlas y reenviarlas
    ls.set("sb_pending", null); ls.set("sb_foto_pend", null); fotoDB.del();
    ls.set("sb_rechazado", { row: p, msg: String(e.message || "").slice(0, 160), t: Date.now() });
  } finally { retrying = false; renderEnvio(); }
}
function renderEnvio() {
  const el = $("#envio"); if (!el) return;
  const rej = ls.get("sb_rechazado", null), pen = ls.get("sb_pending", null);
  if (rej && rej.row) {
    el.className = "envio rej"; el.hidden = false;
    el.innerHTML = `<span>Tu último reporte no se pudo enviar.</span><button type="button" id="envRev">Revisar y reintentar</button><button type="button" class="x" id="envX" aria-label="Descartar">×</button>`;
  } else if (pen) {
    el.className = "envio"; el.hidden = false;
    const conFoto = ls.get("sb_foto_pend", null) != null;
    el.innerHTML = `<span>${conFoto ? "Tu reporte y la foto están guardados en el teléfono y se envían" : "Tu reporte está guardado en el teléfono y se envía"} solo cuando haya señal. Todavía no aparece para los demás.</span>`;
  } else el.hidden = true;
}
document.addEventListener("click", (e) => {
  if (e.target.closest("#envRev")) { resetForm(); openSheet("#sheetReport"); }
  if (e.target.closest("#envX")) { ls.set("sb_rechazado", null); renderEnvio(); }
});
addEventListener("online", retryPending);
setInterval(retryPending, 30000);
// "Enviar mi reporte": el vecino decide a quién mandarlo (comisión vecinal, Municipalidad, familia).
// El código sale del identificador anónimo del celular: es siempre el mismo, sin nombre ni teléfono.
const miCodigo = () => "ME-" + String(deviceId || "").replace(/[^a-z0-9]/gi, "").slice(0, 6).toUpperCase();
function textoMiReporte() {
  const m = ls.get("sb_mine", null); if (!m) return "";
  const f = m.barrio_id && BY_ID[m.barrio_id], L = lvl(m), d = new Date(m.created_at);
  const hh = d.toLocaleString("es-PY", { day: "2-digit", month: "2-digit", hour: "2-digit", minute: "2-digit" });
  return [
    "📍 Mi reporte en " + SITIO_TXT,
    "Código: " + miCodigo() + " · " + hh,
    f ? nomB(f) : CIUDAD,
    "Luz: " + (m.luz ? "tengo" : "no tengo") + " · Agua: " + (m.agua ? "tengo" : "no tengo") + " · Señal: " + ["sin señal", "va y viene", "buena"][L] + (m.operadora ? " (" + m.operadora + ")" : ""),
    ...(ARBOL_ON && m.arbol > 0 ? ["Árbol caído: " + ARB[m.arbol].toLowerCase()] : []),
    "Ubicación aproximada: https://maps.google.com/?q=" + m.lat + "," + m.lng,
    "Reporte anónimo: el código identifica siempre al mismo celular, sin saber de quién es."
  ].join("\n");
}
function miReporteHtml() {
  return `<a class="btn wa mine-wa" href="https://wa.me/" target="_blank" rel="noopener">Enviar mi reporte por WhatsApp</a>
    <details class="anon"><summary>Es anónimo · código <b>${esc(miCodigo())}</b> · <u>¿Qué significa?</u></summary>
    <p>Tu reporte no tiene nombre ni teléfono. El código identifica siempre a este celular, sin saber quién sos, y sirve para hacer el seguimiento: si actualizás tu estado, el código es el mismo. Si lo enviás, quien lo reciba sabrá que el reporte es tuyo.</p></details>`;
}
// el texto se arma al tocar, así sale con el estado más reciente (también después de una actualización rápida)
document.addEventListener("click", (e) => { const a = e.target.closest(".mine-wa"); if (a) a.href = "https://wa.me/?text=" + encodeURIComponent(textoMiReporte()); });
function showDone(st) {
  $("#formWrap").hidden = true; $("#quick").hidden = true; $("#doneWrap").hidden = false;
  $("#doneWrap h3").textContent = st === "offline" ? "Guardado en tu teléfono" : st === "wait" ? "Reporte pendiente" : "¡Gracias! Reporte enviado";
  $("#doneWrap p").textContent = st === "offline"
    ? "No hay conexión ahora. Se envía solo apenas vuelva la señal, mejor si dejás esta página abierta. Hasta entonces no aparece para los demás."
    : st === "wait" ? "Se envía solo en menos de un minuto (hay un límite de 1 reporte por minuto)."
    : "Si algo cambia, actualizá tu estado: así el mapa sigue al día.";
  $("#doneMine").innerHTML = miReporteHtml();
  updateDock();
}

/* ---------- foto del árbol (opcional) ---------- */
async function comprimirFoto(file) {
  let src;
  try { src = await createImageBitmap(file, { imageOrientation: "from-image" }); }
  catch (e) { src = await new Promise((ok, ko) => { const i = new Image(); i.onload = () => ok(i); i.onerror = ko; i.src = URL.createObjectURL(file); }); }
  const w0 = src.width, h0 = src.height, k = Math.min(1, 1280 / Math.max(w0, h0));
  const cv = document.createElement("canvas"); cv.width = Math.round(w0 * k); cv.height = Math.round(h0 * k);
  cv.getContext("2d").drawImage(src, 0, 0, cv.width, cv.height);
  // volver a dibujar en un canvas borra los datos ocultos de la cámara (GPS, modelo)
  return await new Promise((ok) => cv.toBlob(ok, "image/jpeg", 0.72));
}
// foto pendiente: si no hay señal, se guarda en el teléfono (IndexedDB) y se sube junto con el reporte en cola
const fotoDB = (() => {
  const abrir = () => new Promise((ok, ko) => { const r = indexedDB.open("mapa", 1); r.onupgradeneeded = () => r.result.createObjectStore("f"); r.onsuccess = () => ok(r.result); r.onerror = () => ko(r.error); });
  const op = async (modo, fn) => { const db = await abrir(); return new Promise((ok, ko) => { const tx = db.transaction("f", modo), q = fn(tx.objectStore("f")); tx.oncomplete = () => ok(q && q.result); tx.onerror = () => ko(tx.error); }); };
  return {
    set: (b) => op("readwrite", (st) => st.put(b, "pend")).then(() => true).catch(() => false),
    get: () => op("readonly", (st) => st.get("pend")).catch(() => null),
    del: () => op("readwrite", (st) => st.delete("pend")).catch(() => null)
  };
})();
async function subirFoto(blob) {
  const d = new Date(), p = (n) => String(n).padStart(2, "0");
  const id = (crypto.randomUUID ? crypto.randomUUID() : Date.now().toString(36) + Math.random().toString(36).slice(2)).toLowerCase();
  const path = `${d.getFullYear()}${p(d.getMonth() + 1)}${p(d.getDate())}/${id}.jpg`;
  if (DEMO) { DEMO_FOTOS[path] = URL.createObjectURL(blob); return path; }
  const { error } = await sb.storage.from("arboles").upload(path, blob, { contentType: "image/jpeg", upsert: false, cacheControl: "31536000" });
  if (error) throw error;
  return path;
}
function clearFoto() {
  form.foto = null; const i = $("#fotoIn"); if (i) i.value = "";
  const pv = $("#fotoPrev"); if (pv) pv.hidden = true; const lb = $("#fotoLbl"); if (lb) lb.textContent = "Agregar foto del árbol (opcional)";
}
if (FOTO_ON) {
  $("#fotoIn").addEventListener("change", async (e) => {
    const f = e.target.files && e.target.files[0]; if (!f) return;
    $("#fotoLbl").textContent = "Preparando foto…";
    try {
      form.foto = await comprimirFoto(f);
      $("#fotoImg").src = URL.createObjectURL(form.foto); $("#fotoPrev").hidden = false;
      $("#fotoLbl").textContent = "Cambiar foto";
    } catch (er) { console.error(er); clearFoto(); $("#err").textContent = "No se pudo leer esa foto. Probá con otra."; }
  });
  $("#fotoDel").addEventListener("click", clearFoto);
} else { const fb = document.getElementById("fotoBox"); if (fb) fb.remove(); }

/* ---------- actualización rápida: «ya volvió» ---------- */
// ¿Ya se satisfizo? El pedido de asistencia de este dispositivo se puede cerrar desde acá.
function renderAsistQuick() {
  const el = $("#qAsist"); if (!el) return;
  const propias = ASIST_ON ? [...ASISTENCIA.values()].filter((a) => a.device_id === deviceId && a.estado !== "atendido") : [];
  if (!propias.length) { el.hidden = true; el.innerHTML = ""; return; }
  el.hidden = false;
  el.innerHTML = propias.map((a) => `<div class="qasi" data-id="${esc(String(a.id))}">
      <b>Tu pedido de asistencia</b>
      <small>${esc((a.cats || []).join(" · "))}${a.detalle ? " — " + esc(a.detalle) : ""} · ${esc(ago(a.created_at))}</small>
      <span>¿Ya se satisfizo esa necesidad?</span>
      <div class="qasi-b"><button class="good" data-ok="1">Sí, ya está</button><button data-ok="0">Todavía no</button></div>
    </div>`).join("");
}
$("#qAsist").addEventListener("click", async (e) => {
  const b = e.target.closest("button[data-ok]"); if (!b) return;
  const box = b.closest(".qasi"), id = box.dataset.id;
  if (b.dataset.ok === "0") {
    box.classList.add("hecho");
    box.querySelector(".qasi-b").innerHTML = "<small>Gracias. Sigue visible en el mapa.</small>";
    return;
  }
  box.querySelector(".qasi-b").innerHTML = "<small>Guardando…</small>";
  try {
    await store.marcarAsistencia(id);
    const a = ASISTENCIA.get(String(id));
    if (a) { a.estado = "atendido"; AST = null; asistPtsDirty = true; }
    box.classList.add("hecho");
    box.querySelector(".qasi-b").innerHTML = "<small>¡Listo! Tu pedido salió del mapa.</small>";
    renderAsistLista();
    if (view.mode === "asist") renderMap();
  } catch (er) {
    box.querySelector(".qasi-b").innerHTML = `<small style="color:var(--bad)">${esc(er.message || "No se pudo guardar.")}</small><button class="good" data-ok="1">Reintentar</button>`;
  }
});
function renderQuick(mine) {
  const q = $("#quick");
  renderAsistQuick();
  const hayAsist = !$("#qAsist").hidden;   // puede tener un pedido sin haber reportado luz/agua
  q.hidden = !mine && !hayAsist;
  $("#orTxt").hidden = !mine;
  if (!mine) { if (hayAsist) $("#quickTxt").textContent = "Tu pedido de asistencia"; return; }
  const f = mine.barrio_id && BY_ID[mine.barrio_id];
  $("#quickTxt").textContent = "Último reporte " + ago(mine.created_at) + (f ? " · " + nomB(f) : "") + ". ¿Qué cambió?";
  const L = lvl(mine);
  const btns = [
    mine.luz ? ["luz0", "Se cortó la luz", "badb"] : ["luz1", "Volvió la luz", "good"],
    mine.agua ? ["agua0", "Se cortó el agua", "badb"] : ["agua1", "Volvió el agua", "good"],
    L === 2 ? ["sen0", "Se cayó la señal", "badb"] : ["sen2", "Volvió la señal", "good"],
    L === 0 ? ["sen1", "La señal va y viene", "badb"] : L === 1 ? ["sen0", "Ahora sin señal", "badb"] : ["sen1", "La señal va y viene", "badb"],
    ...(!ARBOL_ON ? [] : mine.arbol > 0 ? [["arbol0", "Ya levantaron el árbol", "good"]] : [["arbolForm", "Hay un árbol caído en mi cuadra", "badb"]]),
    ["same", "Sigo igual (confirmar)", "same"]
  ];
  $("#qg").innerHTML = btns.map(([k, t, c]) => `<button class="${c}" data-k="${k}">${t}</button>`).join("");
  $("#qMine").innerHTML = miReporteHtml();
}
function quickRow(k) {
  const mine = ls.get("sb_mine", null); if (!mine) return null;
  const row = { device_id: deviceId, lat: mine.lat, lng: mine.lng, barrio_id: mine.barrio_id, luz: mine.luz, agua: mine.agua,
    senal_nivel: lvl(mine), operadora: mine.operadora, nota: null, recorte: !mine.luz && !!mine.recorte, ...(ARBOL_ON ? { arbol: mine.arbol == null ? null : mine.arbol } : {}), ...(FOTO_ON && mine.arbol > 0 && mine.foto ? { foto: mine.foto } : {}), ...(UBIC_ON && mine.arbol > 0 && mine.arbol_lat ? { arbol_lat: mine.arbol_lat, arbol_lng: mine.arbol_lng } : {}) };
  if (k === "luz1") { row.luz = true; row.recorte = false; }
  if (k === "luz0") { row.luz = false; row.recorte = true; }
  if (k === "arbol0" || k === "arbolNo") { row.arbol = 0; if (FOTO_ON) row.foto = null; if (UBIC_ON) { row.arbol_lat = null; row.arbol_lng = null; } }
  if (k === "agua1") row.agua = true;
  if (k === "agua0") row.agua = false;
  if (k.startsWith("sen")) row.senal_nivel = +k.slice(3);
  row.senal = row.senal_nivel > 0;
  return row;
}
const QLABEL = { arbolNo: "Anotado: no hay árbol caído", arbol0: "Ya levantaron el árbol", luz1: "Volvió la luz", luz0: "Se cortó la luz", agua1: "Volvió el agua", agua0: "Se cortó el agua", sen2: "Volvió la señal", sen1: "La señal va y viene", sen0: "Sin señal", same: "Sigo igual" };
async function quickSend(k) {
  const row = quickRow(k); if (!row) return "no";
  const st = await submit(row);
  renderQuick(ls.get("sb_mine", null)); updateDock();
  const m = ls.get("sb_mine", null); if (m) { form.luz = m.luz; form.agua = m.agua; form.nivel = lvl(m); paintForm(); }
  return st;
}
const stMsg = (st, k) => (st === "sent" ? "¡Listo! " + QLABEL[k] + "." : st === "wait" ? "Anotado. Se envía en menos de un minuto." : "Sin conexión: guardado, se envía cuando vuelva la señal.");
function irAPreguntaArbol() {
  form.arbol = null; paintForm();
  setTimeout(() => { const q = $("#qArbol"); if (q) { q.scrollIntoView({ block: "center", behavior: "smooth" }); q.classList.add("hl"); setTimeout(() => q.classList.remove("hl"), 1600); } }, 320);
}
$("#qg").addEventListener("click", async (e) => {
  const b = e.target.closest("button[data-k]"); if (!b) return;
  const k = b.dataset.k;
  if (k === "arbolForm") return irAPreguntaArbol();
  $$("#qg button").forEach((x) => (x.disabled = true));
  $("#qmsg").textContent = "Enviando…";
  try { const st = await quickSend(k); $("#qmsg").textContent = stMsg(st, k); }
  catch (er) { $("#qmsg").textContent = er.message || "No se pudo enviar."; renderQuick(ls.get("sb_mine", null)); }
});

/* ---------- aviso: «¿cambió algo en tu zona?» ---------- */
// Se muestra cada vez que volvés a entrar, si vecinos de tu barrio reportan algo distinto a tu último estado,
// o si tu reporte tiene más de 1 h.
let nudgeShownFor = "", reingresoPendiente = true;
const esperaAviso = (m) => (m.luz && m.agua && lvl(m) === 2 && !(m.arbol > 0) ? 6 : 1);
function nudgeCheck() {
  const mine = ls.get("sb_mine", null);
  if (!mine || picking || $(".sheet.show")) return;
  // cada vez que alguien que ya reportó vuelve a entrar, se le pregunta (salvo que haya reportado hace menos de 1 h, cuando su dato deja de verse reciente)
  const reingreso = reingresoPendiente; reingresoPendiente = false;
  const minDesde = (Date.now() - new Date(mine.created_at).getTime()) / 60000;
  if (!reingreso && Date.now() - ls.get("sb_nudge_off", 0) < 55 * 60000) return; // descartado hace menos de una hora
  const f = mine.barrio_id && BY_ID[mine.barrio_id];
  const since = Math.max(new Date(mine.created_at).getTime(), Date.now() - 2 * 3600e3);
  const nb = f ? [...reports.values()].filter((r) => r.barrio_id === mine.barrio_id && r.device_id !== deviceId && new Date(r.created_at).getTime() > since) : [];
  const share = (fn) => (nb.length ? nb.filter(fn).length / nb.length : 0), cnt = (fn) => nb.filter(fn).length;
  const zona = f ? "en " + nomB(f) : "cerca tuyo";
  let n = null;
  if (!mine.luz && cnt((r) => r.luz) >= 2 && share((r) => r.luz) >= 0.4)
    n = { id: "luz1", t: `Vecinos ${zona} avisan que volvió la luz. ¿A vos también?`, yes: ["luz1", "Sí, volvió"], no: ["same", "No, sigo igual"] };
  else if (mine.luz && cnt((r) => !r.luz) >= 2 && share((r) => !r.luz) >= 0.5)
    n = { id: "luz0", t: `Vecinos ${zona} reportan cortes de luz. ¿Vos seguís con luz?`, yes: ["same", "Sí, tengo luz"], no: ["luz0", "Se me cortó"] };
  else if (!mine.agua && cnt((r) => r.agua) >= 2 && share((r) => r.agua) >= 0.4)
    n = { id: "agua1", t: `Vecinos ${zona} avisan que volvió el agua. ¿A vos también?`, yes: ["agua1", "Sí, volvió"], no: ["same", "No, sigo igual"] };
  else if (ARBOL_ON && mine.arbol == null)
    n = { id: "arbolq", t: UBIC_ON ? "¿Hay un árbol caído en tu cuadra o viste uno cerca?" : "¿Hay un árbol caído en tu cuadra?", yes: ["arbolNo", "No hay"], no: ["arbolForm", "Sí, hay uno"] };
  // "¿Cambió algo?": cada 1 h a quien le falta algo; a quien tiene todo bien (luz, agua, señal y sin árbol), cada 6 h
  else if (hoursSince(mine.created_at) >= esperaAviso(mine) || (reingreso && minDesde >= esperaAviso(mine) * 60))
    n = { id: "old", t: `¿Cambió algo en tu barrio? Es importante que tu reporte esté actualizado. Tu último reporte fue ${ago(mine.created_at)}.`, yes: ["same", "Sigo igual"], no: ["open", "Sí, actualizar"] };
  if (!n || nudgeShownFor === n.id + mine.created_at) return;
  nudgeShownFor = n.id + mine.created_at;
  $("#nudgeTxt").textContent = n.t;
  $("#nudgeYes").textContent = n.yes[1]; $("#nudgeYes").dataset.k = n.yes[0];
  $("#nudgeNo").textContent = n.no[1]; $("#nudgeNo").dataset.k = n.no[0];
  $("#nudgeMsg").textContent = "";
  $("#nudge").classList.add("show");
}
function nudgeClose(off) { $("#nudge").classList.remove("show"); if (off) ls.set("sb_nudge_off", Date.now()); }
$("#nudgeX").addEventListener("click", () => nudgeClose(true));
$("#nudge").addEventListener("click", async (e) => {
  const b = e.target.closest("button[data-k]"); if (!b) return;
  const k = b.dataset.k;
  if (k === "open") { nudgeClose(false); resetForm(); openSheet("#sheetReport"); return; }
  if (k === "arbolForm") { nudgeClose(false); resetForm(); openSheet("#sheetReport"); irAPreguntaArbol(); return; }
  $$("#nudge button[data-k]").forEach((x) => (x.disabled = true));
  try { const st = await quickSend(k); $("#nudgeMsg").textContent = stMsg(st, k); setTimeout(() => nudgeClose(false), 2200); }
  catch (er) { $("#nudgeMsg").textContent = er.message || "No se pudo enviar."; }
  finally { $$("#nudge button[data-k]").forEach((x) => (x.disabled = false)); }
});
function updateDock() {
  renderEnvio();
  const mine = ls.get("sb_mine", null);
  $("#openReport").lastChild.textContent = mine ? "Actualizar" : "Reportar";
}

/* ---------- puntos de ayuda ---------- */
const TIPOS = [
  { k: "internet", t: "Internet / WiFi", i: '<path d="M2 7a10 10 0 0 1 14 0M4.5 9.5a6.5 6.5 0 0 1 9 0M7 12a3 3 0 0 1 4 0" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round"/><circle cx="9" cy="14.5" r="1.3" fill="currentColor"/>' },
  { k: "carga", t: "Carga de celulares", i: '<path d="M10 1.5 4 10h4.5L7.5 16.5 14 8H9.5z" fill="currentColor"/>' },
  { k: "agua", t: "Agua potable", i: '<path d="M9 2s-5 5.6-5 9a5 5 0 0 0 10 0c0-3.4-5-9-5-9z" fill="currentColor"/>' },
  { k: "comida", t: "Comida", i: '<path d="M2.5 9h13a6.5 6.5 0 0 1-13 0zM6 3v3M9 2v4M12 3v3" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round"/>' },
  { k: "bano", t: "Baño", i: '<text x="9" y="13" text-anchor="middle" font-size="8.5" font-weight="700" fill="currentColor" font-family="system-ui">WC</text>' },
  { k: "refugio", t: "Refugio", i: '<path d="M2.5 9 9 3l6.5 6M4.5 8v7h9V8" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linejoin="round"/>' },
  { k: "otro", t: "Otra ayuda", i: '<path d="M9 4v10M4 9h10" stroke="currentColor" stroke-width="2.2" stroke-linecap="round"/>' }
];
const TK = Object.fromEntries(TIPOS.map((x) => [x.k, x]));
const ico = (k, sz = 18, col = "#fff") => `<svg width="${sz}" height="${sz}" viewBox="0 0 18 18" style="color:${col}" aria-hidden="true">${(TK[k] || TK.otro).i}</svg>`;
const PUNTOS = new Map(), VOTOS = new Map(); // id -> punto ; id -> Map(device -> voto)
function addPunto(p) { PUNTOS.set(String(p.id), p); }
function addVoto(v) {
  const id = String(v.punto_id); const m = VOTOS.get(id) || new Map(); const cur = m.get(v.device_id);
  if (!cur || v.created_at >= cur.created_at) m.set(v.device_id, v); VOTOS.set(id, m);
}
// Estado de un punto de ayuda (misma lógica que los árboles):
// · cerrado: 2 vecinos distintos avisan que ya no está después de la última confirmación, o 2 días sin confirmar
// · un solo aviso no lo cierra: queda visible con la aclaración
// · un punto cerrado se ve como corazón gris durante 24 h y después sale del mapa
function pState(p) {
  const vs = [...(VOTOS.get(String(p.id)) || new Map()).values()];
  const si = vs.filter((v) => v.activo).length, no = vs.filter((v) => !v.activo).length;
  const yesT = [p.created_at, ...vs.filter((v) => v.activo).map((v) => v.created_at)].sort().pop();
  const noAfter = vs.filter((v) => !v.activo && v.created_at > yesT).map((v) => v.created_at).sort();
  if (noAfter.length >= 2) { const t = noAfter[noAfter.length - 1]; return { k: "off", txt: "Avisaron que ya no está · " + ago(t), si, no, lastYes: yesT, offT: t }; }
  const h = hoursSince(yesT);
  if (h > 48) return { k: "off", txt: "Sin confirmar hace más de 2 días", si, no, lastYes: yesT, offT: new Date(Date.parse(yesT) + 48 * 3600e3).toISOString() };
  const nota = noAfter.length === 1 ? " · 1 vecino dice que ya no está" : "";
  if (h > 6) return { k: "old", txt: "Sin confirmar " + ago(yesT) + nota, si, no, lastYes: yesT };
  return { k: "ok", txt: (si ? "Confirmado " : "Publicado ") + ago(yesT) + nota, si, no, lastYes: yesT };
}
const HEART = '<svg class="hz" viewBox="0 0 36 34" aria-hidden="true"><path d="M18 31.5C7.5 24.4 2 18.6 2 11.6 2 6.6 5.8 2.8 10.5 2.8c3.3 0 5.9 1.8 7.5 4.6 1.6-2.8 4.2-4.6 7.5-4.6C30.2 2.8 34 6.6 34 11.6c0 7-5.5 12.8-16 19.9z"/></svg>';
const ayLayer = L.layerGroup(); if (view.ay) ayLayer.addTo(map);
let ayFilter = "";
function contactLink(c) {
  const d = String(c || "").replace(/\D/g, "");
  if (d.length < 6) return "";
  if (/^09\d{8}$/.test(d)) return `<a class="c" href="https://wa.me/595${d.slice(1)}" target="_blank" rel="noopener">WhatsApp ${esc(c)}</a>`;
  return `<a class="c" href="tel:${esc(d)}">Llamar ${esc(c)}</a>`;
}
function puntoPopup(p) {
  const st = pState(p), f = BY_ID[p.barrio_id];
  return `<div class="pp"><h3>${esc(p.nombre)}</h3>
    ${p.es_responsable ? '<div class="by">Publicado por el propio lugar</div>' : ""}
    <div class="m">${f ? esc(nomB(f)) : CIUDAD} · <span class="st ${st.k}">${esc(st.txt)}</span></div>
    <div class="tchips">${(p.tipos || []).map((k) => `<span class="tchip">${ico(k, 13, "#1e3a8a")}${esc((TK[k] || TK.otro).t)}</span>`).join("")}</div>
    ${p.detalle ? `<div style="margin-top:4px">${esc(p.detalle)}</div>` : ""}
    <div class="acts">${contactLink(p.contacto)}
      <button class="y" data-vote="1" data-id="${esc(p.id)}">Sigue activo</button><button class="n" data-vote="0" data-id="${esc(p.id)}">Ya no está</button></div>
    <div class="vmsg" id="vmsg"></div>
    ${st.si || st.no ? `<div class="m" style="margin:4px 0 0">${st.si} confirmaron · ${st.no} dijeron que no está (72 h)</div>` : ""}
  </div>`;
}
let openPuntoId = null;
function openPunto(id) {
  const p = PUNTOS.get(String(id)); if (!p) return;
  openPuntoId = String(id);
  L.popup({ maxWidth: 290, offset: [0, -30], autoPanPaddingTopLeft: [10, TOPPAD], autoPanPaddingBottomRight: [10, 90] })
    .setLatLng([p.lat, p.lng]).setContent(puntoPopup(p)).openOn(map);
}
map.on("popupclose", () => (openPuntoId = null));
$("#map").addEventListener("click", async (e) => {
  const b = e.target.closest("[data-vote]"); if (!b) return;
  const id = b.dataset.id, activo = b.dataset.vote === "1", msg = $("#vmsg");
  const voted = ls.get("sb_votes", {});
  if (voted[id] && Date.now() - voted[id] < 600000) { msg.textContent = "Ya confirmaste este punto hace poco. ¡Gracias!"; return; }
  b.disabled = true; msg.textContent = "Enviando…";
  try {
    const v = await store.insertVoto({ punto_id: isNaN(+id) ? id : +id, device_id: deviceId, activo });
    voted[id] = Date.now(); ls.set("sb_votes", voted);
    addVoto({ ...v, device_id: deviceId }); renderAyuda();
    openPunto(id); setTimeout(() => { const m = $("#vmsg"); if (m) m.textContent = activo ? "¡Gracias por confirmar!" : "Gracias, lo marcamos como no disponible."; }, 30);
  } catch (er) { msg.textContent = er.message || "No se pudo enviar."; b.disabled = false; }
});
function refPoint() {
  const m = ls.get("sb_mine", null);
  if (m) return [m.lat, m.lng];
  const c = map.getCenter(); return [c.lat, c.lng];
}
function distM(a, b) {
  const R = 6371000, t = Math.PI / 180, dLa = (b[0] - a[0]) * t, dLo = (b[1] - a[1]) * t;
  const x = Math.sin(dLa / 2) ** 2 + Math.cos(a[0] * t) * Math.cos(b[0] * t) * Math.sin(dLo / 2) ** 2;
  return 2 * R * Math.asin(Math.sqrt(x));
}
const fmtD = (m) => (m < 1000 ? "a " + Math.round(m / 50) * 50 + " m" : "a " + (m / 1000).toFixed(m < 10000 ? 1 : 0).replace(".", ",") + " km");
/* ---------- pedir asistencia: formulario, lógica y lista ---------- */
// lista de pedidos abiertos (la ven los albergues y quienes ayudan)
function renderAsistLista() {
  const el = $("#asistLista"); if (!el) return;
  const list = [...ASISTENCIA.values()].filter((p) => p.estado !== "atendido")
    .sort((a, b) => (a.created_at < b.created_at ? 1 : -1)).slice(0, 40);
  el.innerHTML = list.length ? list.map((p) => {
    const f = p.barrio_id ? BY_ID[p.barrio_id] : null;
    const cats = (p.cats || []).join(" · ");
    return `<div class="asrow"><div style="flex:1"><b>${esc(f ? nomB(f) : "Sin barrio")}</b><small class="cats">${esc(cats)}${p.detalle ? " — " + esc(p.detalle) : ""}</small></div><small>${ago(p.created_at)}</small></div>`;
  }).join("") : `<div style="padding:10px 0;color:var(--mut);font-size:13px">Todavía no hay pedidos de asistencia.</div>`;
}
const asForm = { lat: null, lng: null, barrio: null, cats: new Set(), otros: false, detalle: "" };
if (ASIST_ON) {
  function renderAsistCats() {
    const ops = ASIST_CATS.map((c) => `<button type="button" data-c="${esc(c)}" aria-pressed="false">${esc(c)}</button>`).join("");
    $("#asistCats").innerHTML = ops + `<button type="button" data-c="otros" aria-pressed="false">Otros</button>`;
  }
  function paintAsist() {
    const f = asForm.barrio;
    $("#asistLocTxt").innerHTML = (asForm.lat != null
      ? (f ? "Pedido en <b>" + esc(nomB(f)) + "</b>" : "Ubicación marcada")
      : "¿Dónde lo necesitás?") +
      "<small>" + (asForm.lat != null ? "Podés cambiarla marcando el mapa." : "Usá tu GPS o marcá el lugar en el mapa") + "</small>";
    $$("#asistCats button").forEach((b) => b.setAttribute("aria-pressed", b.dataset.c === "otros" ? asForm.otros : asForm.cats.has(b.dataset.c)));
    $("#asistOtros").hidden = !asForm.otros;
  }
  function resetAsist() {
    asForm.lat = null; asForm.lng = null; asForm.barrio = null; asForm.cats.clear(); asForm.otros = false; asForm.detalle = "";
    $("#asistDetalle").value = ""; $("#asistCnt").textContent = "0"; $("#asistErr").textContent = "";
    $("#asistWrap").hidden = false; $("#asistOk").hidden = true; $("#asistSend").disabled = false; $("#asistSend").textContent = "Pedir asistencia";
    renderAsistCats(); paintAsist();
  }
  function openAsist() { resetAsist(); openSheet("#sheetAsist"); }
  $("#asistCats").addEventListener("click", (e) => {
    const b = e.target.closest("button[data-c]"); if (!b) return;
    const k = b.dataset.c;
    if (k === "otros") asForm.otros = !asForm.otros;
    else if (asForm.cats.has(k)) asForm.cats.delete(k); else asForm.cats.add(k);
    paintAsist();
  });
  $("#asistDetalle").addEventListener("input", (e) => { asForm.detalle = e.target.value; $("#asistCnt").textContent = e.target.value.length; });
  $("#asistGps").addEventListener("click", () => {
    const err = $("#asistErr"); err.textContent = "";
    if (!navigator.geolocation) { err.textContent = "Este navegador no permite el GPS. Marcá el lugar en el mapa."; return; }
    err.textContent = "Buscando tu ubicación…";
    navigator.geolocation.getCurrentPosition(
      (pos) => {
        const z = zonaDe(pos.coords.latitude, pos.coords.longitude);
        if (!z) { err.textContent = "Estás fuera de las zonas del mapa. Marcá el lugar en el mapa."; return; }
        asForm.lat = pos.coords.latitude; asForm.lng = pos.coords.longitude; asForm.barrio = z.f; err.textContent = ""; paintAsist();
      },
      () => { err.textContent = "No pudimos usar tu ubicación. Marcá el lugar en el mapa."; },
      { enableHighAccuracy: true, timeout: 12000, maximumAge: 60000 }
    );
  });
  const PICK_ASIST = { sheet: "#sheetAsist", done: (c, b) => { asForm.lat = c.lat; asForm.lng = c.lng; asForm.barrio = b || barrioAt(c.lat, c.lng); paintAsist(); } };
  $("#asistPick").addEventListener("click", () => startPick(asForm.lat, asForm.lng, "Mové el mapa hasta el lugar donde necesitás la ayuda.", PICK_ASIST));
  $("#asistSend").addEventListener("click", async () => {
    const err = $("#asistErr"); err.textContent = "";
    const detalle = (asForm.detalle || "").trim();
    if (asForm.lat == null) { err.textContent = "Primero marcá dónde lo necesitás."; return; }
    if (!asForm.cats.size && !asForm.otros) { err.textContent = "Marcá al menos una cosa que necesitás."; return; }
    if (asForm.otros && !detalle) { err.textContent = "Contanos en el cuadro de texto qué necesitás."; return; }
    const cats = [...asForm.cats]; if (asForm.otros) cats.push("Otros");
    const btn = $("#asistSend"); btn.disabled = true; btn.textContent = "Enviando…";
    try {
      const row = await store.insertAsist({ device_id: deviceId, lat: asForm.lat, lng: asForm.lng, barrio_id: asForm.barrio ? asForm.barrio.properties.id : null, cats, detalle: detalle || null, estado: "pendiente" });
      addAsist({ ...row, estado: row.estado || "pendiente" });
      $("#asistWrap").hidden = true; $("#asistOk").hidden = false;
      renderAsistLista();
      if (view.mode === "asist") renderMap();
      if (!DEMO) loadAsistencia(true);
    } catch (e) { err.textContent = e.message || "No se pudo enviar."; }
    finally { btn.disabled = false; btn.textContent = "Pedir asistencia"; }
  });
  // entrada desde la hoja de Ayuda: solo la lista de pedidos, el botón vive en el dock
  const shAy = document.querySelector("#sheetAyuda .sh");
  if (shAy) shAy.insertAdjacentHTML("afterend", `<h3 style="margin:2px 0 6px;font-size:15px">Pedidos de asistencia</h3><div id="asistLista"></div>`);
  const dAs = document.getElementById("openAsist");
  if (dAs) { dAs.style.setProperty("--asist", ASIST_COL); dAs.addEventListener("click", openAsist); }
} else {
  document.querySelector('[data-mode="asist"]')?.remove();
  document.getElementById("openAsist")?.remove();
}

function renderAyuda() {
  ayLayer.clearLayers();
  const ps = [...PUNTOS.values()].map((p) => ({ p, st: pState(p) }));
  for (const { p, st } of ps) {
    const off = st.k === "off";
    if (off && hoursSince(st.offT) > 24) continue; // cerrado hace más de un día: sale del mapa
    const k = (p.tipos || [])[0] || "otro";
    L.marker([p.lat, p.lng], { zIndexOffset: off ? -500 : 0, icon: L.divIcon({ className: "", html: off ? `<div class="ay-m off">${HEART}</div>` : `<div class="ay-m ${st.k}">${HEART}${ico(k, 12)}</div>`, iconSize: off ? [20, 19] : [28, 26], iconAnchor: off ? [10, 18] : [14, 25] }), keyboard: true, title: p.nombre + (off ? " (ya no está)" : "") })
      .on("click", () => openPunto(p.id)).addTo(ayLayer);
  }
  // lista
  const present = TIPOS.filter((t) => ps.some(({ p, st }) => st.k !== "off" && (p.tipos || []).includes(t.k)));
  $("#ayFilter").innerHTML = present.length ? [`<button class="chip sm" data-f="" aria-pressed="${!ayFilter}">Todos</button>`,
    ...present.map((t) => `<button class="chip sm" data-f="${t.k}" aria-pressed="${ayFilter === t.k}">${esc(t.t)}</button>`)].join("") : "";
  const ref = refPoint(), rank = { ok: 0, old: 1, off: 2 };
  const list = ps.filter(({ p }) => !ayFilter || (p.tipos || []).includes(ayFilter))
    .map((x) => ({ ...x, d: distM(ref, [x.p.lat, x.p.lng]) }))
    .sort((a, b) => rank[a.st.k] - rank[b.st.k] || a.d - b.d);
  $("#ayList").innerHTML = list.map(({ p, st, d }) => `<li><button data-pid="${esc(p.id)}" style="${st.k === "off" ? "opacity:.55" : ""}">
      <span class="nm">${esc(p.nombre)}</span><span class="d">${fmtD(d)}</span>
      <span class="tchips">${(p.tipos || []).map((k) => `<span class="tchip">${ico(k, 13, "#1e3a8a")}${esc((TK[k] || TK.otro).t)}</span>`).join("")}</span>
      <span class="sub"><span class="st ${st.k}">${esc(st.txt)}</span>${p.detalle ? " · " + esc(p.detalle.slice(0, 80)) + (p.detalle.length > 80 ? "…" : "") : ""}</span></button></li>`).join("")
    || `<li style="padding:16px 2px;color:var(--mut)">Todavía no hay puntos cargados${ayFilter ? " de este tipo" : ""}. Si tu local o un vecino ofrece internet, carga o agua, ¡cargalo!</li>`;
}
$("#ayFilter").addEventListener("click", (e) => { const b = e.target.closest("[data-f]"); if (!b) return; ayFilter = b.dataset.f; renderAyuda(); });
$("#ayList").addEventListener("click", (e) => {
  const b = e.target.closest("[data-pid]"); if (!b) return;
  const p = PUNTOS.get(b.dataset.pid); closeSheets();
  map.setView([p.lat, p.lng], Math.max(map.getZoom(), 16)); setTimeout(() => openPunto(p.id), 300);
});
$("#openAyuda").addEventListener("click", () => { renderAyuda(); renderAsistLista(); openSheet("#sheetAyuda"); });
const AYUDA_ON = C.PUNTOS_AYUDA !== false;
if (AYUDA_ON) {
  (document.getElementById("arbChip") || document.getElementById("ptsBtn")).insertAdjacentHTML("afterend", `<button class="capa" id="ayChip" aria-pressed="${view.ay}">Ayuda</button>`);
  $("#ayChip").addEventListener("click", (e) => {
    view.ay = !view.ay; e.currentTarget.setAttribute("aria-pressed", view.ay);
    view.ay ? ayLayer.addTo(map) : ayLayer.remove(); saveCapas();
  });
}
// íconos de las capas
{ const sv = (d) => `<svg width="16" height="16" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">${d}</svg>`;
  const IC = { barBtn: sv('<path d="M3 6l6-3 6 3 6-3v15l-6 3-6-3-6 3z"/><path d="M9 3v15M15 6v15"/>'),
    ptsBtn: sv('<circle cx="6" cy="8" r="2.2" fill="currentColor"/><circle cx="16" cy="6" r="2.2" fill="currentColor"/><circle cx="11" cy="15" r="2.2" fill="currentColor"/><circle cx="18" cy="17" r="2.2" fill="currentColor"/>'),
    arbChip: sv('<path d="M12 22v-7"/><path d="M12 15c-4 0-7-2.5-7-6a7 7 0 0 1 14 0c0 3.5-3 6-7 6z"/>'),
    ayChip: sv('<path d="M12 20s-7-4.4-7-10a4 4 0 0 1 7-2.6A4 4 0 0 1 19 10c0 5.6-7 10-7 10z"/>') };
  for (const id in IC) { const b = document.getElementById(id); if (b) b.insertAdjacentHTML("afterbegin", IC[id]); } }
if (!AYUDA_ON) {
  $("#openAyuda").remove();
  $$('[data-dl^="puntos"]').forEach((b) => b.remove());
  // los realtime de puntos se ignoran sin dibujar nada
}
async function loadPuntos() {
  if (!AYUDA_ON) return;
  try { const { puntos, votos } = await store.loadPuntos(); PUNTOS.clear(); VOTOS.clear(); puntos.forEach(addPunto); votos.forEach(addVoto); renderAyuda(); }
  catch (e) { console.error(e); }
}
// formulario de punto
const pt = { tipos: new Set(), lat: null, lng: null };
$("#ptTipos").innerHTML = TIPOS.map((t) => `<button data-t="${t.k}" aria-pressed="false">${ico(t.k, 18, "currentColor")}${esc(t.t)}</button>`).join("");
$("#ptTipos").addEventListener("click", (e) => {
  const b = e.target.closest("[data-t]"); if (!b) return;
  pt.tipos.has(b.dataset.t) ? pt.tipos.delete(b.dataset.t) : pt.tipos.add(b.dataset.t);
  b.setAttribute("aria-pressed", pt.tipos.has(b.dataset.t));
});
const PICK_PUNTO = { sheet: "#sheetPunto", done: (c) => { pt.lat = c.lat; pt.lng = c.lng; paintPtLoc(); } };
function paintPtLoc() {
  if (pt.lat == null) { $("#ptLocTxt").textContent = "Marcá dónde está el lugar"; $("#ptLoc").style.outline = "none"; return; }
  const f = barrioAt(pt.lat, pt.lng);
  $("#ptLocTxt").innerHTML = (f ? "Barrio <b>" + esc(nomB(f)) + "</b>" : CIUDAD) + "<small>Ubicación marcada. Podés cambiarla.</small>";
  $("#ptLoc").style.outline = "2px solid " + COL.ok;
}
$("#openAddPunto").addEventListener("click", () => {
  $("#ptForm").hidden = false; $("#ptDone").hidden = true; $("#ptErr").textContent = "";
  openSheet("#sheetPunto");
});
$("#ptPick").addEventListener("click", () => startPick(pt.lat, pt.lng, "Mové el mapa hasta que el pin quede sobre el lugar.", PICK_PUNTO));
$("#ptGps").addEventListener("click", () => gpsPick($("#ptGps"), PICK_PUNTO, "Ubicación encontrada"));
$("#ptSend").addEventListener("click", async () => {
  const err = $("#ptErr"), nombre = $("#ptNombre").value.trim();
  if (!pt.tipos.size) return (err.textContent = "Elegí al menos una cosa que ofrecen.");
  if (nombre.length < 2) return (err.textContent = "Escribí el nombre del lugar.");
  if (pt.lat == null) return (err.textContent = "Marcá la ubicación del lugar.");
  err.textContent = ""; const b = $("#ptSend"); b.disabled = true; b.textContent = "Publicando…";
  const f = barrioAt(pt.lat, pt.lng);
  try {
    const saved = await store.insertPunto({ device_id: deviceId, nombre, tipos: [...pt.tipos], detalle: $("#ptDetalle").value.trim() || null,
      contacto: $("#ptContacto").value.trim() || null, es_responsable: $("#ptResp").checked,
      lat: Math.round(pt.lat * 1e5) / 1e5, lng: Math.round(pt.lng * 1e5) / 1e5, barrio_id: f ? f.properties.id : null });
    addPunto(saved); if (STATS && DEMO) STATS.puntos++; renderAyuda();
    $("#ptWa").href = "https://wa.me/?text=" + encodeURIComponent(nombre + " ofrece " + [...pt.tipos].map((k) => TK[k].t.toLowerCase()).join(", ") + ". Mirá el mapa: " + shareUrl);
    pt.tipos.clear(); pt.lat = pt.lng = null; $$("#ptTipos button").forEach((x) => x.setAttribute("aria-pressed", "false"));
    ["#ptNombre", "#ptDetalle", "#ptContacto"].forEach((s) => ($(s).value = "")); $("#ptResp").checked = false; paintPtLoc();
    $("#ptForm").hidden = true; $("#ptDone").hidden = false;
  } catch (e) { err.textContent = e.message || "No se pudo publicar."; }
  finally { b.disabled = false; b.textContent = "Publicar punto"; }
});

/* ---------- info útil ---------- */
function renderInfo() {
  const tel = (n) => String(n).replace(/[^0-9+]/g, "");
  const groups = (C.INFO || []).map((g) => `<h3>${esc(g.titulo)}</h3><ul>${g.items.map((it) => {
    const act = it.tel ? `<a href="tel:${esc(tel(it.tel))}">${esc(it.tel.length <= 4 ? it.tel : "Llamar")}</a>`
      : it.wa ? `<a class="wa2" href="https://wa.me/${esc(tel(it.wa))}" target="_blank" rel="noopener">WhatsApp</a>`
      : it.url && /^https:\/\//.test(it.url) ? `<a href="${esc(it.url)}" target="_blank" rel="noopener">Abrir</a>` : "";
    return `<li><span class="t">${esc(it.nombre)}${it.detalle ? `<small>${esc(it.detalle)}</small>` : ""}</span>${act}</li>`;
  }).join("")}</ul>`).join("");
  const tips = (C.CONSEJOS || []).length ? `<h3>Consejos durante el corte</h3><ul class="tips">${C.CONSEJOS.map((t) => `<li>${esc(t)}</li>`).join("")}</ul>` : "";
  const about = `<div class="about"><b>Iniciativa ciudadana independiente</b>, no oficial. Reportes anónimos de vecinos, sin verificar. Código y datos abiertos. <b>Emergencias: 911.</b> <a href="terminos.html" target="_blank" rel="noopener">Términos y privacidad</a>${REPO ? ` · <a href="${esc(REPO)}" target="_blank" rel="noopener">Código abierto</a>` : ""}<span class="mas">El mapa abre en <b>Asistencia</b>, que cuenta pedidos de ayuda. Para ver luz, agua y señal, cambiá la vista con los botones de arriba.</span><span class="mas">Colores del mapa: rojo, crítico; amarillo, complicado; verde, mayormente bien; gris, ${MIN <= 1 ? "sin reportes" : "menos de " + MIN + " reportes"}. El color es más fuerte si el barrio tuvo reportes en la última hora, intermedio entre 1 y 3 h, y tenue si pasaron más de 3 h.</span><span class="mas"><a href="informe.html" target="_blank" rel="noopener">Informe en vivo</a> · <a href="panel.html" target="_blank" rel="noopener">Panel técnico</a></span>${C.GRACIAS ? `<span class="mas gr">${esc(C.GRACIAS)}${REPO ? ` <a href="${esc(REPO.replace(/\/$/, ""))}/blob/main/CHANGELOG.md#gracias" target="_blank" rel="noopener">Ver aportes</a>` : ""}</span>` : ""}</div>`;
  const arbol = C.ARBOLES_WA ? `<button class="btn arbol" id="arbolBtn"><svg width="22" height="22" viewBox="0 0 22 22" aria-hidden="true"><path d="M11 20v-6M11 14c-4 0-6-2.5-6-5.2C5 6 7.6 3 11 3s6 3 6 5.8C17 11.5 15 14 11 14z" fill="none" stroke="currentColor" stroke-width="2" stroke-linejoin="round"/></svg><span>¿Árbol caído? Avisá a la Municipalidad<small>Marcás el lugar y se abre WhatsApp con la ubicación</small></span></button>` : "";
  const nov = (C.NOVEDADES || []).slice(0, 2);
  const novs = nov.length ? `<div class="nov"><b>Novedades</b><ul>${nov.map((n) => `<li><span>${esc(n.fecha)}</span>${esc(n.texto)}</li>`).join("")}</ul>${REPO ? `<a href="${esc(REPO.replace(/\/$/, ""))}/blob/main/CHANGELOG.md" target="_blank" rel="noopener">Ver todas las actualizaciones</a>` : ""}</div>` : "";
  const guia = `<h3>Cómo se usa</h3><ul class="guia">
    <li><b>Solicitar</b> — si necesitás ayuda (agua, alimentos, abrigo, medicamentos, traslado…), marcá qué necesitás y dónde. Tu pedido aparece en el mapa para los albergues y quienes están ayudando. Cuando se resuelva, en <b>Reportar</b> te va a preguntar si ya se satisfizo.</li>
    <li><b>Reportar</b> — contá si tenés luz, agua y señal. Si estás sin luz, podés indicar desde cuándo. Cuando algo cambie, volvé y actualizá con un toque.</li>
    <li><b>Asistencia</b> — cuenta los pedidos de ayuda por barrio: cuantos más, más rojo. Es la vista con la que abre el mapa.</li>
    <li><b>General · Luz · Agua · Señal</b> — el estado combinado del barrio, o cada servicio por separado.</li>
    <li><b>Resumen</b> — las cifras de la ciudad, la evolución hora por hora y los barrios más críticos.</li>
    <li><b>Ayuda</b> — lugares que ofrecen internet, carga o agua, y la lista de pedidos abiertos.</li>
    <li><b>Compartir</b> — manda el link por WhatsApp con un texto listo para el grupo del barrio.</li>
  </ul>`;
  const upd = `<p class="upd">Si un número cambió, ${REPO ? `<a href="${esc(REPO.replace(/\/$/, ""))}/issues" target="_blank" rel="noopener">avisá acá</a>` : "avisá a quien administra el mapa"}.</p>`;
  $("#infoBody").innerHTML = guia + about + arbol + groups + tips + upd;
}
renderInfo();
const PICK_ARBOL = { sheet: "#sheetInfo", done: (c) => {
  const f = barrioAt(c.lat, c.lng);
  const txt = `Hola, quiero reportar un árbol caído${f ? " en el barrio " + nomB(f) : ""}. Ubicación: https://maps.google.com/?q=${c.lat.toFixed(5)},${c.lng.toFixed(5)} (enviado desde ${SITIO_TXT})`;
  const url = "https://wa.me/" + String(C.ARBOLES_WA).replace(/\D/g, "") + "?text=" + encodeURIComponent(txt);
  const w = window.open(url, "_blank", "noopener"); if (!w) location.href = url;
} };
$("#infoBody").addEventListener("click", (e) => {
  if (!e.target.closest("#arbolBtn")) return;
  const m = ls.get("sb_mine", null);
  startPick(m ? m.lat : null, m ? m.lng : null, "Mové el mapa hasta que el pin quede sobre el árbol caído y confirmá.", PICK_ARBOL);
});
$("#openInfo").addEventListener("click", () => openSheet("#sheetInfo"));

/* ---------- compartir ---------- */
const shareUrl = C.SITIO_URL || (location.protocol.startsWith("http") ? location.href.split("#")[0] : "");
$("#waBtn").href = "https://wa.me/?text=" + encodeURIComponent((C.TEXTO_COMPARTIR || "") + " " + shareUrl);

/* ---------- datos abiertos: descargas ---------- */
const COLS = "id," + RCOLS;
async function fetchAll() {
  if (DEMO) return Demo.all();
  const out = [];
  for (let from = 0; from < 500000; from += 1000) {
    const { data, error } = await sb.from("reportes").select(COLS).order("created_at", { ascending: true }).range(from, from + 999);
    if (error) throw error;
    out.push(...data);
    $("#dlMsg").textContent = "Descargando… " + out.length.toLocaleString("es-PY") + " reportes";
    if (data.length < 1000) break;
  }
  return out;
}
const yn = (b) => (b == null ? "" : b ? "si" : "no");
const localIso = (iso) => { const d = new Date(iso), p = (n) => String(n).padStart(2, "0");
  return `${d.getFullYear()}-${p(d.getMonth() + 1)}-${p(d.getDate())} ${p(d.getHours())}:${p(d.getMinutes())}:${p(d.getSeconds())}`; };
// pseudónimo estable por dispositivo: permite contar reportes únicos sin exponer el id original
const pseudo = (id) => { let h = 2166136261; for (const c of String(id)) { h ^= c.charCodeAt(0); h = Math.imul(h, 16777619); } return "r" + (h >>> 0).toString(36); };
function csv(rows) {
  const cell = (v) => { const s = v == null ? "" : String(v); return /[";\n\r]/.test(s) ? '"' + s.replace(/"/g, '""') + '"' : s; };
  // punto y coma + BOM: Excel en español lo abre directo con acentos correctos
  return "﻿" + rows.map((r) => r.map(cell).join(";")).join("\r\n");
}
function save(name, text, type) {
  const url = URL.createObjectURL(new Blob([text], { type }));
  const a = Object.assign(document.createElement("a"), { href: url, download: name });
  document.body.appendChild(a); a.click(); a.remove();
  setTimeout(() => URL.revokeObjectURL(url), 4000);
}
const stamp = () => localIso(new Date().toISOString()).replace(/[: ]/g, "-").slice(0, 16);
function reportRow(r) {
  const f = BY_ID[r.barrio_id];
  return { fecha_hora: localIso(r.created_at), barrio_codigo: r.barrio_id || "", ciudad: f ? f.properties.ciudad || CIUDAD : "", barrio: f ? f.properties.nombre : "Fuera de las ciudades del mapa",
    lat: r.lat, lng: r.lng, luz: yn(r.luz), arbol_caido: r.arbol == null ? "" : (ARB[r.arbol] || "").toLowerCase(), foto_arbol: r.foto ? fotoUrl(r.foto) : "", situacion_luz: r.luz ? "con luz" : r.recorte ? "volvió y se cortó otra vez" : r.sin_luz_desde ? "sin luz desde el corte general" : "sin luz",
    horas_sin_luz: r.sin_luz_desde && !r.luz ? Math.max(0, Math.round((new Date(r.created_at) - new Date(r.sin_luz_desde)) / 3.6e6)) : "", agua: yn(r.agua), senal: LVL[lvl(r)], operadora: r.operadora || "", reportante: pseudo(r.device_id) };
}
function barrioRow(f) {
  const a = AGG[f.properties.id], v = value(a), p = f.properties;
  const o = {};
  for (const op of OPS) { const x = a.ops[op], k = op.toLowerCase(); o[k + "_buena"] = x ? x.l[2] : 0; o[k + "_va_y_viene"] = x ? x.l[1] : 0; o[k + "_sin_senal"] = x ? x.l[0] : 0; }
  return { barrio_codigo: p.id, ciudad: p.ciudad || CIUDAD, barrio: p.nombre, poblacion_2022: p.pob ?? "", viviendas_2022: p.viv ?? "", reportes: a.n,
    pct_sin_luz: a.n ? Math.round((a.luz0 / a.n) * 100) : "", sin_luz_desde_el_corte: a.desdeCorte, volvio_y_se_corto: a.rec, pct_sin_agua: a.n ? Math.round((a.agua0 / a.n) * 100) : "",
    pct_sin_senal: a.n ? Math.round((a.sen0 / a.n) * 100) : "", pct_senal_va_y_viene: a.n ? Math.round((a.sen1 / a.n) * 100) : "", indice_critico: a.n ? Math.round(a.crit * 100) : "",
    estado: a.n < MIN ? "sin datos suficientes" : a.crit >= 0.6 ? "rojo" : a.crit >= 0.3 ? "amarillo" : "verde",
    ultimo_reporte: a.last ? localIso(a.last) : "", ventana_horas: view.hours, ...o };
}
const toTable = (objs) => (objs.length ? [Object.keys(objs[0]), ...objs.map((o) => Object.values(o))] : [["sin datos"]]);
$("#open").addEventListener("click", async (e) => {
  const b = e.target.closest("[data-dl]"); if (!b) return;
  const msg = $("#dlMsg"); msg.textContent = "Preparando…";
  try {
    const k = b.dataset.dl;
    if (k === "barrios-csv") {
      AGG = aggregate();
      save(`semaforo-barrios-${perShort().replace(" ", "")}-${stamp()}.csv`, csv(toTable(FEATS.map(barrioRow))), "text/csv;charset=utf-8");
    } else if (k === "barrios-geojson") {
      AGG = aggregate();
      const fc = { type: "FeatureCollection", features: FEATS.map((f) => ({ type: "Feature", properties: barrioRow(f), geometry: f.geometry })) };
      save(`semaforo-barrios-${perShort().replace(" ", "")}-${stamp()}.geojson`, JSON.stringify(fc), "application/geo+json");
    } else if (k === "arboles-csv") {
      const rows = arbolCells().sort((a, b) => b.max - a.max || b.n - a.n).map((c) => ({ urgencia: ARB[c.max].toLowerCase(), lat: c.lat, lng: c.lng,
        barrio: BY_ID[c.barrio_id] ? nomB(BY_ID[c.barrio_id]) : "", vecinos_que_reportan: c.n,
        sobre_cables: c.lv[4], corta_el_paso: c.lv[3], ocupa_un_carril: c.lv[2], en_la_vereda: c.lv[1],
        ultimo_reporte: localIso(c.last), google_maps: `https://maps.google.com/?q=${c.lat},${c.lng}`, fotos: c.fotos.map(fotoUrl).filter(Boolean).join(" ") }));
      save(`arboles-caidos-${perShort().replace(" ", "")}-${stamp()}.csv`, csv(toTable(rows)), "text/csv;charset=utf-8");
    } else if (k === "cambios-csv") {
      const lbl = { volvio: "volvió", se_corto: "se cortó", mejoro: "mejoró", empeoro: "empeoró" };
      const rows = [...CAMBIOS].sort((a, b) => (a.created_at < b.created_at ? -1 : 1)).map((c) => ({ fecha_hora: localIso(c.created_at), barrio_codigo: c.barrio_id || "",
        barrio: BY_ID[c.barrio_id] ? nomB(BY_ID[c.barrio_id]) : "Fuera de las ciudades del mapa", servicio: c.servicio === "senal" ? "señal" : c.servicio, cambio: lbl[c.cambio] || c.cambio }));
      save(`semaforo-cambios-24h-${stamp()}.csv`, csv(toTable(rows)), "text/csv;charset=utf-8");
    } else if (k.startsWith("puntos")) {
      const rows = [...PUNTOS.values()].map((p) => { const st = pState(p), f = BY_ID[p.barrio_id];
        return { id: p.id, nombre: p.nombre, ofrece: (p.tipos || []).map((x) => (TK[x] || TK.otro).t).join(", "), detalle: p.detalle || "", contacto: p.contacto || "",
          publicado_por_el_lugar: yn(p.es_responsable), barrio_codigo: p.barrio_id || "", barrio: f ? f.properties.nombre : "", lat: p.lat, lng: p.lng,
          creado: localIso(p.created_at), estado: { ok: "activo", old: "sin confirmar reciente", off: "no disponible" }[st.k],
          ultima_confirmacion: st.lastYes ? localIso(st.lastYes) : "", confirmaciones_72h: st.si, reportes_no_esta_72h: st.no }; });
      if (k === "puntos-csv") save(`semaforo-puntos-ayuda-${stamp()}.csv`, csv(toTable(rows)), "text/csv;charset=utf-8");
      else save(`semaforo-puntos-ayuda-${stamp()}.geojson`, JSON.stringify({ type: "FeatureCollection",
        features: rows.map((r) => ({ type: "Feature", properties: r, geometry: { type: "Point", coordinates: [r.lng, r.lat] } })) }), "application/geo+json");
    } else {
      const rows = (await fetchAll()).map(reportRow);
      if (k === "reportes-csv") save(`semaforo-reportes-${stamp()}.csv`, csv(toTable(rows)), "text/csv;charset=utf-8");
      else save(`semaforo-reportes-${stamp()}.geojson`, JSON.stringify({ type: "FeatureCollection",
        features: rows.map((r) => ({ type: "Feature", properties: r, geometry: { type: "Point", coordinates: [r.lng, r.lat] } })) }), "application/geo+json");
      msg.textContent = rows.length.toLocaleString("es-PY") + " reportes descargados.";
      return;
    }
    msg.textContent = "Descargado.";
  } catch (er) { console.error(er); msg.textContent = "No se pudo descargar. Revisá tu conexión."; }
});
if (REPO) $("#open").insertAdjacentHTML("beforeend", `<p class="api">Código abierto (MIT): <a href="${esc(REPO)}" target="_blank" rel="noopener">${esc(REPO.replace("https://", ""))}</a>. Cualquiera puede proponer mejoras.</p>`);
if (!DEMO) {
  $("#api").innerHTML = `API pública (JSON, sin registro): <code>${esc(C.SUPABASE_URL)}/rest/v1/ultimos?select=*</code> con el encabezado <code>apikey</code> = la clave pública del proyecto. Más detalles en TECNICO.md del repositorio.`;
}

/* ---------- modo prueba ---------- */
if (DEMO) {
  $("#demo").classList.add("show");
  $("#demoSeed").addEventListener("click", () => {
    const list = Demo.all().filter((r) => !String(r.device_id).startsWith("ejemplo-"));
    let k = 0;
    for (const f of FEATS) {
      const sev = Math.random(); // cada barrio con su propia gravedad
      const n = Math.floor(Math.random() * 9);
      const [w, s, e, nn] = f._bb;
      for (let i = 0; i < n; i++) {
        let lat, lng, tries = 0;
        do { lat = s + Math.random() * (nn - s); lng = w + Math.random() * (e - w); } while (barrioAt(lat, lng) !== f && ++tries < 40);
        if (tries >= 40) continue;
        const luz = Math.random() > sev, op = OPS[Math.floor(Math.random() * OPS.length)];
        list.push({ device_id: "ejemplo-" + k++, lat: +lat.toFixed(3), lng: +lng.toFixed(3), barrio_id: f.properties.id,
          luz, ...(() => { const rc = !luz && Math.random() < 0.25; return { recorte: rc }; })(), agua: Math.random() > sev * 0.8, ...(() => { const q = Math.random(), L = q < sev * 0.5 ? 0 : q < sev ? 1 : 2; return { senal: L > 0, senal_nivel: L }; })(), operadora: op, nota: null,
          created_at: new Date(Date.now() - Math.random() * 5 * 3600e3).toISOString() });
      }
    }
    const hist = [];
    for (const r of list.filter((x) => String(x.device_id).startsWith("ejemplo-")).slice(0, 220)) {
      if (ARBOL_ON) r.arbol = Math.random() < 0.82 ? 0 : 1 + Math.floor(Math.random() * 4);
      if (Math.random() < 0.55) {
        const t0 = new Date(r.created_at).getTime(), back = (1 + Math.random() * 10) * 3600e3;
        hist.push({ ...r, luz: !r.luz, created_at: new Date(t0 - back).toISOString() });
      }
    }
    list.push(...hist);
    ls.set(Demo.key, list); reports.clear(); list.forEach(upsert); render(); loadCambios(true);
    const now = Date.now(), iso = (h) => new Date(now - h * 3.6e6).toISOString();
    const ej = [
      ["Ejemplo · Bar de la esquina", ["internet", "carga"], "Starlink gratis, pedí la clave en caja.", -25.2865, -57.6105, 1, true],
      ["Ejemplo · Parroquia del barrio", ["agua", "carga", "bano"], "Agua potable para llevar, traé tu bidón.", -25.3005, -57.5920, 3, false],
      ["Ejemplo · Club vecinal", ["comida", "refugio"], "Olla popular al mediodía.", -25.3150, -57.6230, 8, false],
      ["Ejemplo · Farmacia de turno", ["carga"], "Enchufes en la vereda hasta las 20 h.", -25.2780, -57.5800, 30, true]
    ].map(([nombre, tipos, detalle, lat, lng, h, r], i) => ({ id: "ej" + i, device_id: "ejemplo-p" + i, nombre, tipos, detalle, contacto: null, es_responsable: r, lat, lng,
      barrio_id: (barrioAt(lat, lng) || { properties: {} }).properties.id || null, created_at: iso(h) }));
    ls.set(Demo.pk, [...ls.get(Demo.pk, []).filter((p) => !String(p.id).startsWith("ej")), ...ej]);
    ls.set(Demo.vk, [...ls.get(Demo.vk, []), { punto_id: "ej0", device_id: "ejemplo-v1", activo: true, created_at: iso(0.3) }]);
    loadPuntos(); loadStats();
  });
  // solo en modo prueba: muestra el aviso de «cambios en tu zona» para verlo
  $("#demo").insertAdjacentHTML("beforeend", '<button id="demoNudge">Ver aviso</button>');
  $("#demoNudge").addEventListener("click", () => {
    let mine = ls.get("sb_mine", null);
    if (!mine) {
      const f = FEATS.find((x) => x.properties.nombre === "Sajonia") || FEATS[0];
      const c = map.getCenter(), ring = (f.geometry.type === "Polygon" ? f.geometry.coordinates : f.geometry.coordinates[0])[0];
      mine = { device_id: deviceId, lat: ring[0][1], lng: ring[0][0], barrio_id: f.properties.id, luz: false, agua: true, senal: true, senal_nivel: 2,
        operadora: OPS[0], nota: null, recorte: false, created_at: new Date(Date.now() - 3600e3).toISOString() };
      ls.set("sb_mine", mine); upsert(mine); render(); updateDock();
    }
    const f = BY_ID[mine.barrio_id], zona = f ? "en " + nomB(f) : "cerca tuyo";
    closeSheets();
    $("#nudgeTxt").textContent = mine.luz ? `Vecinos ${zona} reportan cortes de luz. ¿Vos seguís con luz?` : `Vecinos ${zona} avisan que volvió la luz. ¿A vos también?`;
    $("#nudgeYes").textContent = mine.luz ? "Sí, tengo luz" : "Sí, volvió"; $("#nudgeYes").dataset.k = mine.luz ? "same" : "luz1";
    $("#nudgeNo").textContent = mine.luz ? "Se me cortó" : "No, sigo igual"; $("#nudgeNo").dataset.k = mine.luz ? "luz0" : "same";
    $("#nudgeMsg").textContent = ""; $("#nudge").classList.add("show");
  });
  $("#demoClear").addEventListener("click", () => { CAMBIOS = []; ls.set(Demo.key, []); ls.set(Demo.pk, []); ls.set(Demo.vk, []); ls.set("sb_mine", null); reports.clear(); PUNTOS.clear(); VOTOS.clear(); render(); renderAyuda(); loadStats(); updateDock(); });
}

/* ---------- arranque ---------- */
async function load() {
  try {
    const rows = await store.load();
    if (!DEMO) reports.clear();
    rows.forEach(upsert);
    lastLoad = Date.now(); loadErr = false;
    render();
    if (ASIST_ON) loadAsistencia();   // en paralelo: si la tabla no existe todavía, no afecta al mapa
  } catch (e) {
    console.error(e); loadErr = true; renderLive();
    // si la base no responde, reintenta con espera al azar (20–60 s) para no golpearla todos a la vez
    if (!lastLoad) setTimeout(load, 20000 + Math.random() * 40000);
  }
}
// límites de las ciudades (línea marcada) y su nombre con el mapa alejado
// fuera del Gran Asunción el mapa se oscurece: un polígono del tamaño del mundo con las ciudades como huecos
if (window.CIUDADES) {
  map.createPane("mascara"); map.getPane("mascara").style.zIndex = 350; map.getPane("mascara").style.pointerEvents = "none";
  const mundo = [[-85, -180], [-85, 180], [85, 180], [85, -180]];
  const huecos = window.CIUDADES.features.map((f) => f.geometry.coordinates[0].map(([x, y]) => [y, x]));
  L.polygon([mundo, ...huecos], { pane: "mascara", stroke: false, fillColor: "#0b1016", fillOpacity: 0.25, interactive: false }).addTo(map);
}
map.on("moveend", () => {
  if (arbOn && (zoomArb !== map.getZoom() || !limiteArb.contains(map.getBounds()))) renderArboles();
});
const ciudLayer = L.geoJSON(window.CIUDADES || { type: "FeatureCollection", features: [] }, {
  style: { color: "#1b1f24", weight: 2.2, opacity: 0.55, fill: false }, interactive: false,
}).addTo(map);
const ciudLabels = L.layerGroup((window.CIUDADES ? window.CIUDADES.features : []).map((f) =>
  L.tooltip({ permanent: true, direction: "center", className: "clabel", interactive: false }).setLatLng([f.properties.lat, f.properties.lng]).setContent(f.properties.nombre)));
// nombres de barrios: se crean solo con zoom ≥ 14 y solo los que están en pantalla (más liviano en celulares)
const conNombre = new Set();
function etiquetas() {
  const z = map.getZoom();
  if (z < 14) { if (!map.hasLayer(ciudLabels)) ciudLabels.addTo(map); }
  else if (map.hasLayer(ciudLabels)) ciudLabels.remove();
  if (z < 14) { conNombre.forEach((l) => l.unbindTooltip()); conNombre.clear(); return; }
  const vb = map.getBounds().pad(0.2);
  layer.eachLayer((l) => {
    if (l.feature && l.feature.properties.fondo) return;   // la zona de fondo no lleva nombre
    const ver = vb.intersects(l.getBounds());
    if (ver && !conNombre.has(l)) { l.bindTooltip(l.feature.properties.nombre, { permanent: true, direction: "center", className: "blabel", interactive: false }); conNombre.add(l); }
    else if (!ver && conNombre.has(l)) { l.unbindTooltip(); conNombre.delete(l); }
  });
}
const zoomCls = () => { $("#map").classList.toggle("showlabels", map.getZoom() >= 14); etiquetas(); };
map.on("zoomend", zoomCls);
map.on("moveend", () => { if (map.getZoom() >= 14) etiquetas(); });
// El mapa abre encuadrado en el casco urbano: las localidades ribereñas se ven al alejar,
// pero el primer vistazo tiene que ser la ciudad (si no, el zoom se va a 10 km y no se lee).
const _urb = L.featureGroup(layer.getLayers().filter((l) => l.feature && l.feature.properties.urbano));
const _vista = _urb.getLayers().length ? _urb : layer;
map.fitBounds(_vista.getBounds(), { paddingTopLeft: [8, layout() + 8], paddingBottomRight: [8, 80] });
zoomCls();
render();
load().then(() => { if (!POLL) store.subscribe(); retryPending(); });
setTimeout(() => { if (!DEMO && !lastLoad) { slowLoad = true; renderLive(); } }, 12000);
// consulta de reportes nuevos: intervalo con variación al azar (para no pegarle todos juntos a la base)
// y que se espacia solo, hasta 5 min, si la base responde lento o con error
if (POLL) {
  const base = Math.max(30, C.POLL_SEGUNDOS || 60) * 1000;
  let espera = base;
  const ciclo = () => setTimeout(async () => {
    const t0 = Date.now(), fallos = pollFails;
    try { await pollNuevos(); } catch (e) {}
    const lento = Date.now() - t0 > 6000 || pollFails > fallos;
    espera = lento ? Math.min(espera * 2, 300000) : base;
    ciclo();
  }, espera * (0.85 + Math.random() * 0.3));
  ciclo();
}
loadPuntos(); loadStats();
// Ahorro de tráfico: con el canal en vivo funcionando, los datos llegan solos.
// Solo se recarga todo si el canal se cortó (cada 3 min) o como control cada 20 min.
let lastFull = Date.now();
setInterval(() => {
  if (DEMO || document.visibilityState !== "visible") return;
  const age = Date.now() - lastFull;
  if ((!live && !POLL && age > 3 * 60000) || age > 20 * 60000) { lastFull = Date.now(); load(); loadPuntos(); }
}, 60000);
setInterval(() => { if (document.visibilityState === "visible") loadStats(); }, 5 * 60000);
setInterval(() => { if (!DEMO && POLL && document.visibilityState === "visible") loadPuntos(); }, 5 * 60000);
updateDock();
// respaldo por si el canal en vivo se corta: recarga cada 2 minutos
setInterval(renderLive, 60000);
setInterval(() => { try { nudgeCheck(); } catch (e) {} }, 5 * 60000);
document.addEventListener("visibilitychange", () => {
  if (!DEMO && document.visibilityState === "visible" && Date.now() - lastFull > 10 * 60000) { lastFull = Date.now(); load(); loadPuntos(); loadStats(); }
});
/* ---------- contador anónimo de visitas ----------
   Al abrir: 1 registro. Mientras el mapa está en pantalla: 1 "ping" cada 5 min,
   para saber cuánta gente hay en simultáneo. Si falla, no pasa nada. */
(function () {
  if (DEMO || C.CONTAR_VISITAS === false || !sb) return;
  const sesion = (crypto.randomUUID ? crypto.randomUUID() : Date.now().toString(36) + Math.random().toString(36).slice(2));
  let off = false;
  const enviar = (tipo) => {
    if (off) return;
    sb.from("visitas").insert({ device_id: deviceId, sesion, tipo, nuevo: tipo === "inicio" && PRIMERA_VISITA })
      .then(({ error, status }) => { if (error && (status === 404 || status === 401 || status === 403 || /visitas/.test(error.message || ""))) off = true; })
      .catch(() => {});
  };
  setTimeout(() => enviar("inicio"), 3000 + Math.random() * 4000);
  setInterval(() => { if (document.visibilityState === "visible") enviar("ping"); }, 5 * 60000);
})();
})();
