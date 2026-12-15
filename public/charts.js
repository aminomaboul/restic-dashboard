// charts.js — graphiques en escalier (SVG, sans dépendance) pour l'historique restic.
// Les couleurs viennent des variables CSS (thème clair/sombre automatique).
(() => {
  'use strict';

  const HEIGHT = 230;
  const M = { l: 58, r: 16, t: 12, b: 26 };         // marges du graphique
  const UNITS = ['o', 'Ko', 'Mo', 'Go', 'To', 'Po'];
  const nf = new Intl.NumberFormat('fr-FR');
  const nfCompact = new Intl.NumberFormat('fr-FR', { notation: 'compact', maximumFractionDigits: 1 });
  const esc = (s) => String(s ?? '').replace(/[&<>"']/g, (c) =>
    ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));

  const DEFS = [
    { key: 'repo_size',   title: 'Taille totale (somme des derniers snapshots)',                   kind: 'bytes', single: true, zero: false },
    { key: 'files_new',   title: 'Nouveaux fichiers sauvegardés, par hôte',  kind: 'count' },
    { key: 'files_total', title: 'Total de fichiers sauvegardés, par hôte',  kind: 'count' },
    { key: 'duration',    title: 'Durée de sauvegarde, par hôte (minutes)',  kind: 'minutes' },
  ];

  // ---------- formats ----------
  function fmtBytes(n) {
    let i = 0;
    while (n >= 1024 && i < UNITS.length - 1) { n /= 1024; i++; }
    return (i === 0 ? n.toFixed(0) : n.toFixed(n >= 100 ? 0 : n >= 10 ? 1 : 2)) + ' ' + UNITS[i];
  }
  const fmtMinutes = (m) => (m >= 100 ? m.toFixed(0) : m.toFixed(1)) + ' min';
  const FULL = { bytes: fmtBytes, count: (v) => nf.format(v), minutes: fmtMinutes };

  const fmtDate = (t) => new Date(t * 1000).toLocaleString('fr-FR',
    { day: '2-digit', month: 'short', year: 'numeric', hour: '2-digit', minute: '2-digit' });

  // ---------- échelles ----------
  function niceNum(x, round) {
    const e = Math.floor(Math.log10(x));
    const f = x / Math.pow(10, e);
    const n = round ? (f < 1.5 ? 1 : f < 3 ? 2 : f < 7 ? 5 : 10)
                    : (f <= 1 ? 1 : f <= 2 ? 2 : f <= 5 ? 5 : 10);
    return n * Math.pow(10, e);
  }

  function niceTicks(a, b, n) {
    const step = niceNum(niceNum(b - a, false) / (n - 1), true);
    const first = Math.floor(a / step + 1e-9);
    const last = Math.ceil(b / step - 1e-9);
    const out = [];
    for (let k = first; k <= last; k++) out.push(+(k * step).toFixed(12));
    return out;
  }

  // Axe Y : bornes "propres" + graduations avec leur libellé
  function yAxis(def, series) {
    let lo = Infinity, hi = -Infinity;
    for (const s of series) for (const [, v] of s.pts) { lo = Math.min(lo, v); hi = Math.max(hi, v); }
    if (!isFinite(lo)) { lo = 0; hi = 1; }

    let scale = 1, unit = '';
    if (def.kind === 'bytes') {
      const u = hi > 0 ? Math.min(UNITS.length - 1, Math.max(0, Math.floor(Math.log(hi) / Math.log(1024)))) : 0;
      scale = Math.pow(1024, u);
      unit = ' ' + UNITS[u];
    }
    let a = lo / scale, b = hi / scale;
    if (def.zero === false) {                       // échelle ajustée aux données (ex. taille du dépôt)
      const pad = b > a ? (b - a) * 0.15 : (b * 0.02 || 1);
      a = Math.max(0, a - pad); b += pad;
    } else {
      a = 0;
      if (b <= 0) b = 1;
    }
    const vals = niceTicks(a, b, 5);
    const label = (v) => def.kind === 'bytes' ? +v.toFixed(3) + unit
                       : def.kind === 'minutes' ? +v.toFixed(1) + ' min'
                       : nfCompact.format(v);
    return {
      lo: vals[0] * scale,
      hi: vals[vals.length - 1] * scale,
      ticks: vals.map((v) => ({ v: v * scale, label: label(v) })),
    };
  }

  const dm = (d) => d.toLocaleDateString('fr-FR', { day: '2-digit', month: '2-digit' });

  // Axe X : graduations sur des débuts de jour / de mois locaux
  function xTicks(t0, t1, width) {
    const maxN = Math.max(2, Math.floor(width / 80));
    const span = t1 - t0;
    const out = [];
    if (span <= 3 * 86400) {                        // quelques heures / jours : graduations horaires
      const step = [1, 2, 3, 6, 12, 24].find((h) => span / (h * 3600) <= maxN) || 24;
      let d = new Date(t0 * 1000);
      d.setMinutes(0, 0, 0);
      d.setHours(Math.floor(d.getHours() / step) * step);
      for (; d.getTime() / 1000 <= t1; d = new Date(d.getTime() + step * 3600000)) {
        const t = d.getTime() / 1000;
        if (t < t0) continue;
        out.push({ t, label: d.getHours() === 0 ? dm(d)
          : d.toLocaleTimeString('fr-FR', { hour: '2-digit', minute: '2-digit' }) });
      }
      return out;
    }
    const step = [1, 2, 5, 7, 14, 30, 60, 90, 180, 365].find((d) => span / (d * 86400) <= maxN) || 365;
    const start = new Date(t0 * 1000);
    start.setHours(0, 0, 0, 0);
    for (let i = 0; ; i++) {
      const d = step >= 30
        ? new Date(start.getFullYear(), start.getMonth() + i * Math.round(step / 30), 1)
        : new Date(start.getFullYear(), start.getMonth(), start.getDate() + i * step);
      const t = d.getTime() / 1000;
      if (t > t1) break;
      if (t < t0) continue;
      out.push({ t, label: step >= 30
        ? d.toLocaleDateString('fr-FR', { month: 'short', year: '2-digit' }) : dm(d) });
    }
    return out;
  }

  // dernière valeur connue à l'instant t (courbe en escalier)
  function valueAt(pts, t) {
    let lo = 0, hi = pts.length - 1, found = -1;
    while (lo <= hi) {
      const mid = (lo + hi) >> 1;
      if (pts[mid][0] <= t) { found = mid; lo = mid + 1; } else hi = mid - 1;
    }
    return found < 0 ? null : pts[found][1];
  }

  // ---------- données -> séries ----------
  function buildSeries(def, data) {
    if (def.key === 'repo_size') {
      const pts = data.repo_size || [];
      return pts.length ? [{ name: 'Somme des derniers snapshots', cls: 's0', pts }] : [];
    }
    const by = data[def.key] || {};
    return (data.hosts || [])
      .map((h, i) => ({
        host: h,                                     // clé stable (masquage via la légende)
        name: h || '(hôte inconnu)',
        cls: 's' + (i % 6),                          // même hôte = même couleur sur tous les graphiques
        pts: (by[h] || []).map(([t, v]) => [t, def.kind === 'minutes' ? v / 60 : v]),
      }))
      .filter((s) => s.pts.length);
  }

  // ---------- rendu ----------
  const charts = [];

  function draw(ch) {
    const w = ch.body.clientWidth;
    if (w < 80) return;
    const { def, series } = ch;

    if (!series.length) {
      ch.body.innerHTML = `<p class="chart-empty">${esc(ch.msg)}</p>`;
      return;
    }

    const pw = w - M.l - M.r, ph = HEIGHT - M.t - M.b;
    const t0 = ch.t0, t1 = ch.t1 > ch.t0 ? ch.t1 : ch.t0 + 3600;
    const ax = yAxis(def, series);
    const X = (t) => M.l + (t - t0) / (t1 - t0) * pw;
    const Y = (v) => M.t + ph - (v - ax.lo) / (ax.hi - ax.lo) * ph;
    const f = (n) => n.toFixed(1);

    let g = '';
    for (const k of ax.ticks) {
      const y = f(Y(k.v));
      g += `<line class="grid" x1="${M.l}" x2="${w - M.r}" y1="${y}" y2="${y}"/>` +
           `<text class="ylab" x="${M.l - 8}" y="${y}" dy="0.32em" text-anchor="end">${esc(k.label)}</text>`;
    }
    for (const k of xTicks(t0, t1, pw)) {
      const x = f(X(k.t));
      g += `<line class="grid v" x1="${x}" x2="${x}" y1="${M.t}" y2="${M.t + ph}"/>` +
           `<text class="xlab" x="${x}" y="${HEIGHT - 8}" text-anchor="middle">${esc(k.label)}</text>`;
    }

    for (const s of series) {
      let d = '';
      s.pts.forEach(([t, v], i) => { d += i ? `H${f(X(t))}V${f(Y(v))}` : `M${f(X(t))} ${f(Y(v))}`; });
      d += `H${f(X(t1))}`;                           // la dernière valeur court jusqu'à "maintenant"
      if (def.single) g += `<path class="area ${s.cls}" d="${d}V${f(M.t + ph)}H${f(X(s.pts[0][0]))}Z"/>`;
      g += `<path class="line ${s.cls}" d="${d}"/>`;
      if (s.pts.length === 1) g += `<circle class="dot ${s.cls}" cx="${f(X(s.pts[0][0]))}" cy="${f(Y(s.pts[0][1]))}" r="3.5"/>`;
    }

    g += `<g class="hover" visibility="hidden"><line class="guide" y1="${M.t}" y2="${M.t + ph}"/>` +
         series.map((s) => `<circle class="mark ${s.cls}" r="4"/>`).join('') + '</g>';

    ch.body.innerHTML =
      `<svg width="${w}" height="${HEIGHT}" viewBox="0 0 ${w} ${HEIGHT}" role="img" aria-label="${esc(def.title)}">${g}</svg>` +
      '<div class="tip" hidden></div>';

    const svg = ch.body.querySelector('svg');
    const tip = ch.body.querySelector('.tip');
    const hover = svg.querySelector('.hover');
    const guide = hover.querySelector('.guide');
    const marks = hover.querySelectorAll('.mark');
    const fmt = FULL[def.kind];

    const hide = () => { hover.setAttribute('visibility', 'hidden'); tip.hidden = true; };

    svg.addEventListener('pointerleave', hide);
    svg.addEventListener('pointermove', (e) => {
      const px = e.clientX - svg.getBoundingClientRect().left;
      if (px < M.l || px > w - M.r) return hide();
      const t = t0 + (px - M.l) / pw * (t1 - t0);

      const rows = [];
      marks.forEach((m) => m.setAttribute('visibility', 'hidden'));
      series.forEach((s, i) => {
        const v = valueAt(s.pts, t);
        if (v == null) return;                       // la série n'a pas encore commencé
        rows.push({ s, v });
        marks[i].setAttribute('cx', f(px));
        marks[i].setAttribute('cy', f(Y(v)));
        marks[i].setAttribute('visibility', 'visible');
      });
      if (!rows.length) return hide();

      guide.setAttribute('x1', f(px));
      guide.setAttribute('x2', f(px));
      hover.setAttribute('visibility', 'visible');

      // un seul graphique à une courbe : date + valeur ; sinon date + hôtes + valeurs
      tip.innerHTML = `<div class="tip-date">${esc(fmtDate(t))}</div>` + rows.map(({ s, v }) => def.single
        ? `<div class="tip-row"><b>${esc(fmt(v))}</b></div>`
        : `<div class="tip-row ${s.cls}"><i></i><span>${esc(s.name)}</span><b>${esc(fmt(v))}</b></div>`).join('');
      tip.hidden = false;
      const tw = tip.offsetWidth;
      const left = px + 14 + tw > w ? px - tw - 14 : px + 14;
      tip.style.left = Math.max(4, left) + 'px';
      tip.style.top = M.t + 'px';
    });
  }

  // ---------- état partagé par les 4 graphiques : période et hôtes masqués (mémorisés) ----------
  const prefs = {
    get(k, d) { try { const v = localStorage.getItem('restic-dash:' + k); return v == null ? d : JSON.parse(v); } catch (_) { return d; } },
    set(k, v) { try { localStorage.setItem('restic-dash:' + k, JSON.stringify(v)); } catch (_) { /* stockage indisponible */ } },
  };
  const PERIODS = [[7, '7 j'], [30, '30 j'], [90, '90 j'], [0, 'Tout']];
  let period = prefs.get('period', 0);
  if (!PERIODS.some(([d]) => d === period)) period = 0;
  const hidden = new Set(prefs.get('hidden', []));
  let lastData = null;
  let barEl = null;

  // Ne garde que la fenêtre [t0, ...] : la valeur en vigueur à t0 devient le premier point
  function clip(pts, t0) {
    let i = 0;
    while (i < pts.length && pts[i][0] <= t0) i++;
    return i === 0 ? pts : [[t0, pts[i - 1][1]], ...pts.slice(i)];
  }

  function mount(root) {
    root.innerHTML = '';
    charts.length = 0;

    barEl = document.createElement('div');
    barEl.className = 'charts-bar';
    barEl.innerHTML = '<span>Période</span><div class="seg" role="group" aria-label="Période">' +
      PERIODS.map(([d, label]) => `<button type="button" data-days="${d}">${label}</button>`).join('') + '</div>';
    barEl.addEventListener('click', (e) => {
      const b = e.target.closest('button[data-days]');
      if (!b) return;
      period = +b.dataset.days;
      prefs.set('period', period);
      render();
    });
    root.appendChild(barEl);

    for (const def of DEFS) {
      const el = document.createElement('section');
      el.className = 'panel chart';
      el.innerHTML = `<div class="panel-head"><h2>${esc(def.title)}</h2><div class="legend"></div></div>` +
                     '<div class="chart-body"></div>';
      root.appendChild(el);
      const ch = { def, series: [], t0: 0, t1: 0, msg: 'Chargement…',
                   body: el.querySelector('.chart-body'), legend: el.querySelector('.legend') };
      // clic sur un hôte de la légende : le masque/affiche sur les graphiques « par hôte » et remet les axes à l'échelle
      ch.legend.addEventListener('click', (e) => {
        const b = e.target.closest('button[data-host]');
        if (!b) return;
        const h = b.dataset.host;
        if (hidden.has(h)) hidden.delete(h); else hidden.add(h);
        prefs.set('hidden', [...hidden]);
        render();
      });
      new ResizeObserver(() => draw(ch)).observe(ch.body);
      charts.push(ch);
    }
  }

  function render() {
    const data = lastData || {};
    const err = data.error;
    const base = charts.map((ch) => (err ? [] : buildSeries(ch.def, data)));

    // axe du temps commun à tous les graphiques
    let first = Infinity, t1 = data.until || 0;
    for (const list of base) for (const s of list) {
      first = Math.min(first, s.pts[0][0]);
      t1 = Math.max(t1, s.pts[s.pts.length - 1][0]);
    }
    if (!isFinite(first)) first = t1;
    const t0 = period ? Math.max(first, t1 - period * 86400) : first;

    if (barEl) barEl.querySelectorAll('button').forEach((b) =>
      b.setAttribute('aria-pressed', String(+b.dataset.days === period)));

    charts.forEach((ch, i) => {
      const all = base[i];
      ch.series = all.filter((s) => !hidden.has(s.host))
        .map((s) => ({ ...s, pts: clip(s.pts, t0) }))
        .filter((s) => s.pts.length);
      ch.t0 = t0;
      ch.t1 = t1;
      ch.msg = err ? 'Historique indisponible : ' + err
        : all.length && !ch.series.length ? 'Aucun hôte affiché : clique sur un nom dans la légende.'
        : 'Pas encore de données.';
      ch.legend.innerHTML = ch.def.single
        ? (all.length && all[0].pts.length < 2 ? '<span class="hint">Historique en cours de constitution</span>' : '')
        : all.map((s) => `<button type="button" class="${s.cls}${hidden.has(s.host) ? ' off' : ''}" ` +
            `data-host="${esc(s.host)}" aria-pressed="${!hidden.has(s.host)}" title="Afficher / masquer"><i></i>${esc(s.name)}</button>`).join('');
      draw(ch);
    });
  }

  function update(data) {
    lastData = data || {};
    render();
  }

  window.ResticCharts = { mount, update };
})();
