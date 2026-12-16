(() => {
  'use strict';

  const state = {
    cfg: { title: 'Restic Dashboard', warn_after_hours: 48, critical_after_hours: 168, refresh_seconds: 60 },
    data: null,
    sortKey: 'status',
    sortAsc: false,
    filter: '',
    open: new Set(),
    timer: null,
    check: null,
  };

  const $ = (id) => document.getElementById(id);
  const esc = (s) => String(s ?? '').replace(/[&<>"']/g, (c) =>
    ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));

  // ---------- formatage ----------
  const UNITS = ['o', 'Ko', 'Mo', 'Go', 'To', 'Po'];
  function bytes(n) {
    n = Number(n) || 0;
    let i = 0;
    while (n >= 1024 && i < UNITS.length - 1) { n /= 1024; i++; }
    return (i === 0 ? n.toFixed(0) : n.toFixed(n >= 100 ? 0 : n >= 10 ? 1 : 2)) + ' ' + UNITS[i];
  }
  const int = (n) => (Number(n) || 0).toLocaleString('fr-FR');

  // restic renvoie des nanosecondes ; Date.parse n'en accepte que 3 de façon fiable
  function parseTime(s) {
    if (!s) return null;
    const t = Date.parse(String(s).replace(/(\.\d{3})\d+/, '$1'));
    return Number.isNaN(t) ? null : t;
  }

  function duration(ms) {
    if (ms == null || ms < 0) return '—';
    const s = Math.round(ms / 1000);
    if (s < 60) return s + ' s';
    const m = Math.floor(s / 60);
    if (m < 60) return m + ' min ' + String(s % 60).padStart(2, '0') + ' s';
    const h = Math.floor(m / 60);
    return h + ' h ' + String(m % 60).padStart(2, '0') + ' min';
  }

  function ago(ms) {
    const s = Math.max(0, Math.round(ms / 1000));
    if (s < 60) return 'à l’instant';
    const m = Math.floor(s / 60);
    if (m < 60) return 'il y a ' + m + ' min';
    const h = Math.floor(m / 60);
    if (h < 48) return 'il y a ' + h + ' h';
    return 'il y a ' + Math.floor(h / 24) + ' j';
  }

  const fullDate = (t) => t == null ? '—' :
    new Date(t).toLocaleString('fr-FR', { dateStyle: 'medium', timeStyle: 'medium' });

  // ---------- modèle ----------
  const STATUS_RANK = { crit: 2, warn: 1, ok: 0 };
  const STATUS_LABEL = { ok: 'OK', warn: 'Ancien', crit: 'Critique' };

  function rows() {
    const now = Date.now();
    const groups = (state.data && state.data.groups) || [];
    const out = [];
    for (const g of groups) {
      const snap = (g.snapshots || [])[0];
      if (!snap) continue;
      const sum = snap.summary || {};
      const t = parseTime(snap.time);
      const start = parseTime(sum.backup_start);
      const end = parseTime(sum.backup_end);
      const ageH = t == null ? Infinity : (now - t) / 3600000;
      const status = ageH >= state.cfg.critical_after_hours ? 'crit'
                   : ageH >= state.cfg.warn_after_hours ? 'warn' : 'ok';
      const tags = (g.group_key && g.group_key.tags) || snap.tags || [];
      out.push({
        snap, sum, status, t, ageMs: t == null ? null : now - t,
        count: g.snapshot_count ?? (g.snapshots || []).length,
        tag: tags.join(', ') || '(sans tag)',
        host: snap.hostname || (g.group_key && g.group_key.hostname) || '—',
        paths: snap.paths || [],
        duration: start != null && end != null ? end - start : null,
        files: sum.total_files_processed ?? null,
        added: sum.data_added ?? null,
        total: sum.total_bytes_processed ?? null,
      });
    }
    return out;
  }

  function sorted(list) {
    const k = state.sortKey;
    const dir = state.sortAsc ? 1 : -1;
    const val = (r) => {
      switch (k) {
        case 'status': return STATUS_RANK[r.status] * 1e15 + (r.ageMs ?? 0);
        case 'tag': return r.tag.toLowerCase();
        case 'host': return r.host.toLowerCase();
        case 'time': return r.t ?? 0;
        default: return r[k] ?? -1;
      }
    };
    return list.slice().sort((a, b) => {
      const x = val(a), y = val(b);
      return (x < y ? -1 : x > y ? 1 : a.tag.localeCompare(b.tag)) * dir;
    });
  }

  // ---------- rendu ----------
  // 48 -> "2 j", 36 -> "36 h"
  const span = (h) => (h % 24 === 0 ? h / 24 + ' j' : h + ' h');

  // Tuile « Intégrité » : résultat du dernier restic check (check.pl)
  function integrityTile() {
    const c = state.check;
    if (!state.cfg.check_enabled) return ['Intégrité', 'Désactivé', '', 'section [check] de config.ini'];
    if (!c || !c.finished_at) return ['Intégrité', '—', '', 'en attente du premier check'];
    if (!c.ok) return ['Intégrité', 'Erreur', 'crit', String(c.message || '').split('\n').pop().slice(0, 80)];
    const what = c.read_data_subset ? `structure + données ${c.read_data_subset}` : 'structure';
    return ['Intégrité', 'OK', 'ok', `${ago(Date.now() - c.finished_at * 1000)} · ${what}`];
  }

  function renderTiles(list) {
    const d = state.data || {};
    const count = (s) => list.filter((r) => r.status === s).length;
    const latest = list.reduce((m, r) => (r.t != null && r.t > m ? r.t : m), 0);
    const totalSize = list.reduce((n, r) => n + (r.total || 0), 0);
    const snaps = d.total_snapshots ?? list.reduce((n, r) => n + r.count, 0);
    const tiles = [
      ['Snapshots', int(snaps), '', `${int(list.length)} tag${list.length > 1 ? 's' : ''}`],
      integrityTile(),
      ['OK', int(count('ok')), 'ok', `< ${span(state.cfg.warn_after_hours)}`],
      ['Critiques', int(count('crit')), count('crit') ? 'crit' : '', `> ${span(state.cfg.critical_after_hours)}`],
      ['Dernier backup', latest ? ago(Date.now() - latest) : '—', '', latest ? fullDate(latest) : ''],
      ['Données sources', bytes(totalSize), '', 'somme des derniers snapshots'],
    ];
    $('tiles').innerHTML = tiles.map(([label, value, cls, sub]) =>
      `<div class="tile"><div class="label">${esc(label)}</div>` +
      `<div class="value ${cls}">${esc(value)}</div>` +
      `<div class="sub">${esc(sub)}</div></div>`).join('');
  }

  function detailHtml(r) {
    const s = r.sum, sn = r.snap;
    const item = (k, v) => `<div><dt>${esc(k)}</dt><dd>${v}</dd></div>`;
    return '<dl class="detail-grid">' + [
      item('Chemins', r.paths.map((p) => `<code>${esc(p)}</code>`).join('<br>') || '—'),
      item('Début', esc(fullDate(parseTime(s.backup_start)))),
      item('Fin', esc(fullDate(parseTime(s.backup_end)))),
      item('Utilisateur', esc(sn.username || '—')),
      item('Version restic', esc(sn.program_version || '—')),
      item('Snapshots (ce tag)', int(r.count)),
      item('Snapshot', `<code>${esc(sn.short_id || '')}</code>`),
      item('Snapshot parent', sn.parent ? `<code>${esc(sn.parent.slice(0, 8))}</code>` : '—'),
      item('Fichiers (nouveaux / modifiés / inchangés)',
           `${int(s.files_new)} / ${int(s.files_changed)} / ${int(s.files_unmodified)}`),
      item('Dossiers (nouveaux / modifiés / inchangés)',
           `${int(s.dirs_new)} / ${int(s.dirs_changed)} / ${int(s.dirs_unmodified)}`),
      item('Blobs (données / arbres)', `${int(s.data_blobs)} / ${int(s.tree_blobs)}`),
      item('Données ajoutées', `${bytes(s.data_added)} (compressé : ${bytes(s.data_added_packed)})`),
      item('Octets traités', bytes(s.total_bytes_processed)),
    ].join('') + '</dl>';
  }

  function renderTable(list) {
    const f = state.filter.trim().toLowerCase();
    const shown = sorted(list.filter((r) =>
      !f || [r.tag, r.host, r.paths.join(' '), r.snap.short_id].join(' ').toLowerCase().includes(f)));

    $('empty').hidden = shown.length > 0;
    $('rows').innerHTML = shown.map((r) => {
      const id = r.snap.id || r.tag;
      const open = state.open.has(id);
      return `<tr class="row" data-id="${esc(id)}">` +
        `<td><span class="badge ${r.status}">${STATUS_LABEL[r.status]}</span></td>` +
        `<td class="tag">${esc(r.tag)}</td>` +
        `<td>${esc(r.host)}</td>` +
        `<td title="${esc(fullDate(r.t))}">${r.ageMs == null ? '—' : esc(ago(r.ageMs))}</td>` +
        `<td class="num">${esc(duration(r.duration))}</td>` +
        `<td class="num">${r.files == null ? '—' : int(r.files)}</td>` +
        `<td class="num">${r.added == null ? '—' : esc(bytes(r.added))}</td>` +
        `<td class="num">${r.total == null ? '—' : esc(bytes(r.total))}</td>` +
        '</tr>' +
        (open ? `<tr class="detail"><td colspan="8">${detailHtml(r)}</td></tr>` : '');
    }).join('');

    document.querySelectorAll('#table th').forEach((th) => {
      th.classList.toggle('sorted', th.dataset.sort === state.sortKey);
      th.classList.toggle('asc', th.dataset.sort === state.sortKey && state.sortAsc);
    });
  }

  function render() {
    const d = state.data || {};
    document.title = state.cfg.title;
    $('title').textContent = state.cfg.title;

    const banner = $('banner');
    if (d.error) {
      banner.hidden = false;
      banner.textContent = d.error + (d.last_success_at
        ? ` — dernières données valides : ${fullDate(d.last_success_at * 1000)}` : '');
    } else {
      banner.hidden = true;
    }

    $('updated').textContent = d.generated_at
      ? 'Collecte : ' + fullDate(d.generated_at * 1000) : 'Pas encore de collecte';
    $('foot').textContent = d.repo ? 'Dépôt : ' + d.repo : '';

    const list = rows();
    renderTiles(list);
    renderTable(list);
  }

  // ---------- chargement ----------
  async function load() {
    try {
      const res = await fetch('/api/snapshots', { cache: 'no-store' });
      if (!res.ok) throw new Error('HTTP ' + res.status);
      state.data = await res.json();
    } catch (e) {
      state.data = { error: 'Impossible de joindre le serveur : ' + e.message, groups: [] };
    }
    try {
      const res = await fetch('/api/check', { cache: 'no-store' });
      state.check = res.ok ? await res.json() : null;
    } catch (_) { state.check = null; }
    render();
    loadHistory();
  }

  async function loadHistory() {
    try {
      const res = await fetch('/api/history', { cache: 'no-store' });
      if (!res.ok) throw new Error('HTTP ' + res.status);
      ResticCharts.update(await res.json());
    } catch (e) {
      ResticCharts.update({ error: e.message });
    }
  }

  // Bouton : lance collect.pl côté serveur, puis affiche le nouveau JSON
  async function refresh() {
    const btn = $('refresh');
    if (btn.disabled) return;
    btn.disabled = true;
    btn.classList.add('loading');
    try {
      const res = await fetch('/api/refresh', { method: 'POST', cache: 'no-store' });
      if (!res.ok) throw new Error('HTTP ' + res.status);
      state.data = await res.json();
    } catch (e) {
      state.data = Object.assign({ groups: [] }, state.data, { ok: false, error: 'Rafraîchissement impossible : ' + e.message });
    } finally {
      btn.disabled = false;
      btn.classList.remove('loading');
    }
    render();
    loadHistory();
  }

  function schedule() {
    clearInterval(state.timer);
    if (state.cfg.refresh_seconds > 0) state.timer = setInterval(load, state.cfg.refresh_seconds * 1000);
  }

  async function init() {
    ResticCharts.mount($('charts'));
    try {
      const res = await fetch('/api/config', { cache: 'no-store' });
      if (res.ok) Object.assign(state.cfg, await res.json());
    } catch (_) { /* valeurs par défaut */ }

    $('refresh').addEventListener('click', refresh);
    $('filter').addEventListener('input', (e) => { state.filter = e.target.value; render(); });
    $('table').querySelector('thead').addEventListener('click', (e) => {
      const th = e.target.closest('th');
      if (!th) return;
      const key = th.dataset.sort;
      if (state.sortKey === key) state.sortAsc = !state.sortAsc;
      else { state.sortKey = key; state.sortAsc = key === 'tag' || key === 'host'; }
      render();
    });
    $('rows').addEventListener('click', (e) => {
      const tr = e.target.closest('tr.row');
      if (!tr) return;
      const id = tr.dataset.id;
      state.open.has(id) ? state.open.delete(id) : state.open.add(id);
      render();
    });

    await load();
    schedule();
    // les statuts dépendent de l'heure : on recalcule même sans nouvelle donnée
    setInterval(render, 60000);
  }

  init();
})();
