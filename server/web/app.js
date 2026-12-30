'use strict';
// RomRunner Server web page. Plain JS, no build step. All text goes in via
// textContent, never innerHTML, so game names can't inject markup.

const $ = (id) => document.getElementById(id);
const state = { me: null, games: [], systems: [], byId: {}, filter: 'all', query: '', current: null };

function el(tag, props = {}, ...kids) {
  const e = document.createElement(tag);
  for (const [k, v] of Object.entries(props)) {
    if (k === 'class') e.className = v;
    else if (k === 'style') e.style.cssText = v;
    else if (k.startsWith('on')) e.addEventListener(k.slice(2), v);
    else e.setAttribute(k, v);
  }
  for (const k of kids) if (k != null) e.append(k);
  return e;
}

async function api(path, { method = 'GET', body, raw } = {}) {
  const opts = { method, headers: { 'X-RomRunner': '1' }, credentials: 'same-origin' };
  if (body !== undefined) {
    opts.headers['Content-Type'] = 'application/json';
    opts.body = JSON.stringify(body);
  }
  const res = await fetch(path, opts);
  if (res.status === 401 && path !== '/api/login') { showLogin(); throw new Error('Please sign in again.'); }
  const data = await res.json().catch(() => ({}));
  if (!res.ok) throw new Error(data.error || `HTTP ${res.status}`);
  return raw ? res : data;
}

function size(n) {
  if (!n) return '0 B';
  const u = ['B', 'KB', 'MB', 'GB', 'TB'];
  const i = Math.min(u.length - 1, Math.floor(Math.log(n) / Math.log(1024)));
  return `${(n / 1024 ** i).toFixed(i ? 1 : 0)} ${u[i]}`;
}

let toastTimer;
function toast(msg) {
  const t = $('toast');
  t.textContent = msg;
  t.hidden = false;
  clearTimeout(toastTimer);
  toastTimer = setTimeout(() => (t.hidden = true), 3000);
}

function showError(id, err) {
  const p = $(id);
  p.textContent = err ? err.message || String(err) : '';
  p.hidden = !err;
}

// ---- sign-in ----

function showLogin() {
  $('app').hidden = true;
  $('login').hidden = false;
  $('login-form').password.value = '';
}

$('login-form').addEventListener('submit', async (e) => {
  e.preventDefault();
  const f = e.target;
  showError('login-error', null);
  try {
    await api('/api/login', { method: 'POST', body: { user: f.user.value.trim(), password: f.password.value } });
    await start();
  } catch (err) {
    showError('login-error', err);
  }
});

async function start() {
  try {
    state.me = await api('/api/me');
  } catch {
    return showLogin();
  }
  document.body.classList.toggle('is-admin', !!state.me.admin);
  document.title = state.me.server;
  $('server-name').textContent = state.me.server;
  $('login-title').textContent = state.me.server;
  $('who').textContent = `Signed in as ${state.me.name}${state.me.admin ? ' (admin)' : ''} · v${state.me.version}`;
  $('login').hidden = true;
  $('app').hidden = false;
  if (!state.systems.length) {
    state.systems = await api('/api/systems');
    for (const s of state.systems) state.byId[s.id] = s;
    const sel = $('g-system');
    sel.replaceChildren(...state.systems.map((s) => el('option', { value: s.id }, s.fullName)));
  }
  await load();
}

// ---- library ----

async function load() {
  const lib = await api('/api/library');
  state.games = lib.games;
  const parts = [`${lib.games.length} games`, size(lib.bytes)];
  if (lib.diskTotal) parts.push(`${size(lib.diskFree)} free of ${size(lib.diskTotal)}`);
  $('summary').textContent = parts.join(' · ');
  render();
}

function render() {
  const counts = {};
  for (const g of state.games) counts[g.system] = (counts[g.system] || 0) + 1;
  if (state.filter !== 'all' && !counts[state.filter]) state.filter = 'all';
  const chip = (id, label, n) =>
    el('button', { class: 'chip' + (state.filter === id ? ' on' : ''), onclick: () => { state.filter = id; render(); } },
      label, el('span', { class: 'n' }, String(n)));
  const chips = [chip('all', 'All', state.games.length)];
  for (const s of state.systems) if (counts[s.id]) chips.push(chip(s.id, s.name, counts[s.id]));
  $('systems').replaceChildren(...chips);
  $('systems').hidden = state.games.length === 0;

  const q = state.query.toLowerCase();
  const shown = state.games.filter((g) =>
    (state.filter === 'all' || g.system === state.filter) && (!q || g.title.toLowerCase().includes(q) || g.path.toLowerCase().includes(q)));
  $('grid').replaceChildren(...shown.map(card));
  $('empty').hidden = state.games.length > 0;
}

function art(g, big) {
  const s = state.byId[g.system] || { name: g.system, color: '#666' };
  const box = el('div', { class: 'art', style: `background:linear-gradient(135deg, ${s.color}55, ${s.color}22)` });
  const ph = el('div', { class: 'ph' }, s.name);
  if (g.cover) {
    const img = el('img', { src: g.cover, alt: '', loading: 'lazy', referrerpolicy: 'no-referrer' });
    img.addEventListener('error', () => img.replaceWith(ph));
    box.append(img);
  } else box.append(ph);
  if (!big) box.append(el('span', { class: 'badge', style: `background:${s.color}` }, s.name));
  return box;
}

function card(g) {
  const note = g.multiFile ? ' · multi-file' : '';
  return el('button', { class: 'game', onclick: () => openGame(g), title: g.path },
    art(g),
    el('div', { class: 'meta' }, el('span', { class: 't' }, g.title), el('span', { class: 's' }, size(g.size) + note)));
}

$('search').addEventListener('input', (e) => { state.query = e.target.value; render(); });

// ---- game dialog ----

function openGame(g) {
  state.current = g;
  const s = state.byId[g.system];
  $('g-title').textContent = g.title;
  const cover = $('g-cover');
  cover.hidden = !g.cover;
  if (g.cover) { cover.src = g.cover; cover.onerror = () => (cover.hidden = true); }
  const rows = [['System', s ? s.fullName : g.system], ['File', g.path], ['Size', size(g.size)],
    ['Added', new Date(g.modified).toLocaleDateString()]];
  if (s && !s.builtIn) rows.push(['Plays in', 'another app (RomRunner hands it over)']);
  if (g.multiFile) rows.push(['Note', 'A cue sheet with track files: download it on a computer. The app lists single-file games (try .chd).']);
  $('g-info').replaceChildren(...rows.flatMap(([k, v]) => [el('dt', {}, k), el('dd', {}, v)]));
  $('g-name').value = g.path.split('/').pop();
  $('g-system').value = g.system;
  $('g-download').href = 'files/' + g.path.split('/').map(encodeURIComponent).join('/');
  showError('g-error', null);
  $('dlg-game').showModal();
}

$('g-save').addEventListener('click', async () => {
  const g = state.current;
  try {
    await api('/api/move', { method: 'POST', body: { id: g.id, name: $('g-name').value.trim(), system: $('g-system').value } });
    $('dlg-game').close();
    toast('Saved');
    await load();
  } catch (err) { showError('g-error', err); }
});

$('g-delete').addEventListener('click', async () => {
  const g = state.current;
  const btn = $('g-delete');
  if (btn.dataset.armed !== '1') {
    btn.dataset.armed = '1';
    btn.textContent = 'Tap again to delete';
    setTimeout(() => { btn.dataset.armed = ''; btn.textContent = 'Delete'; }, 3000);
    return;
  }
  btn.dataset.armed = '';
  btn.textContent = 'Delete';
  try {
    await api('/api/delete', { method: 'POST', body: { id: g.id } });
    $('dlg-game').close();
    toast('Moved to the trash folder (.trash)');
    await load();
  } catch (err) { showError('g-error', err); }
});

// ---- upload ----

function guessSystem(name) {
  const ext = name.split('.').pop().toLowerCase();
  const matches = state.systems.filter((s) => s.ext.includes(ext));
  if (['bin', 'zip', '7z', 'img', 'iso', 'ciso'].includes(ext)) return null;
  return matches.length ? matches[0].id : null;
}

async function queueFiles(files) {
  files = [...files].filter((f) => f.size > 0 && f.name.includes('.'));
  if (!files.length) return;
  const sure = [], unsure = [];
  for (const f of files) (guessSystem(f.name) ? sure : unsure).push(f);
  if (unsure.length) {
    const rows = unsure.map((f) => {
      const sel = el('select', {}, ...state.systems.map((s) => el('option', { value: s.id }, s.fullName)));
      const ext = f.name.split('.').pop().toLowerCase();
      const fit = state.systems.find((s) => s.ext.includes(ext) || (s.also || []).includes(ext));
      if (fit) sel.value = fit.id;
      if (state.filter !== 'all') sel.value = state.filter;
      return { f, sel, row: el('div', { class: 'u-row' }, el('span', {}, f.name), sel) };
    });
    $('u-list').replaceChildren(...rows.map((r) => r.row));
    const ok = await new Promise((resolve) => {
      const dlg = $('dlg-upload');
      dlg.addEventListener('close', () => resolve(dlg.returnValue === 'ok'), { once: true });
      dlg.showModal();
    });
    if (ok) for (const r of rows) sure.push(Object.assign(r.f, { _system: r.sel.value }));
  }
  for (const f of sure) await upload(f);
  await load();
}

function upload(file) {
  return new Promise((resolve) => {
    const bar = el('i');
    const status = el('span', { class: 'muted' }, 'Starting…');
    const box = el('div', { class: 'up' }, el('div', { class: 'row1' }, el('span', {}, file.name), status), el('div', { class: 'bar' }, bar));
    $('uploads').hidden = false;
    $('uploads').append(box);
    const params = new URLSearchParams({ name: file.name });
    if (file._system) params.set('system', file._system);
    const xhr = new XMLHttpRequest();
    xhr.open('POST', '/api/upload?' + params);
    xhr.setRequestHeader('X-RomRunner', '1');
    xhr.setRequestHeader('Content-Type', 'application/octet-stream');
    const t0 = Date.now();
    xhr.upload.onprogress = (e) => {
      if (!e.lengthComputable) return;
      bar.style.width = `${(100 * e.loaded) / e.total}%`;
      const rate = e.loaded / Math.max(1, (Date.now() - t0) / 1000);
      status.textContent = `${size(e.loaded)} of ${size(e.total)} · ${size(rate)}/s`;
    };
    const finish = (ok, msg) => {
      box.classList.add(ok ? 'done' : 'fail');
      bar.style.width = '100%';
      status.textContent = msg;
      if (ok) setTimeout(() => { box.remove(); if (!$('uploads').children.length) $('uploads').hidden = true; }, 4000);
      else box.append(el('button', { onclick: () => { box.remove(); if (!$('uploads').children.length) $('uploads').hidden = true; } }, 'Dismiss'));
      resolve(ok);
    };
    xhr.onload = () => {
      let data = {};
      try { data = JSON.parse(xhr.responseText); } catch {}
      if (xhr.status === 201) finish(true, `Added to ${data.path.split('/')[0]}`);
      else if (xhr.status === 401) { finish(false, 'Signed out'); showLogin(); }
      else finish(false, data.error || `Failed (${xhr.status})`);
    };
    xhr.onerror = () => finish(false, 'Connection lost');
    xhr.send(file);
  });
}

$('btn-upload').addEventListener('click', () => $('file-input').click());
$('file-input').addEventListener('change', (e) => { queueFiles(e.target.files); e.target.value = ''; });

let dragDepth = 0;
const canDrop = (e) => state.me && state.me.admin && [...(e.dataTransfer?.types || [])].includes('Files');
window.addEventListener('dragenter', (e) => { if (!canDrop(e)) return; e.preventDefault(); dragDepth++; $('drop').hidden = false; });
window.addEventListener('dragover', (e) => { if (canDrop(e)) e.preventDefault(); });
window.addEventListener('dragleave', (e) => { if (!canDrop(e)) return; if (--dragDepth <= 0) { dragDepth = 0; $('drop').hidden = true; } });
window.addEventListener('drop', (e) => {
  if (!canDrop(e)) return;
  e.preventDefault();
  dragDepth = 0;
  $('drop').hidden = true;
  queueFiles(e.dataTransfer.files);
});

// ---- menu, connect, users, password ----

$('btn-menu').addEventListener('click', (e) => { e.stopPropagation(); $('menu').hidden = !$('menu').hidden; });
document.addEventListener('click', () => ($('menu').hidden = true));
$('btn-connect').addEventListener('click', openConnect);

function openConnect() {
  $('c-address').textContent = state.me.address;
  $('c-insecure').hidden = location.protocol === 'https:' || ['localhost', '127.0.0.1'].includes(location.hostname);
  $('dlg-connect').showModal();
}
$('c-copy').addEventListener('click', async () => {
  try { await navigator.clipboard.writeText(state.me.address); toast('Address copied'); } catch { toast('Copy it by hand'); }
});

$('menu').addEventListener('click', async (e) => {
  const act = e.target.closest('button')?.dataset.act;
  if (!act) return;
  if (act === 'logout') { await api('/api/logout', { method: 'POST' }).catch(() => {}); showLogin(); }
  if (act === 'connect') openConnect();
  if (act === 'rescan') { const r = await api('/api/rescan', { method: 'POST' }); toast(`${r.games} games`); await load(); }
  if (act === 'users') { await loadUsers(); $('dlg-users').showModal(); }
  if (act === 'password') { $('pw-current').value = $('pw-new').value = ''; showError('pw-error', null); $('dlg-password').showModal(); }
});

async function loadUsers() {
  const users = await api('/api/users');
  $('users-list').replaceChildren(...users.map((u) => el('tr', {},
    el('td', {}, el('b', {}, u.name)),
    el('td', { class: 'muted' }, u.admin ? 'Admin' : 'Player'),
    el('td', {}, u.name.toLowerCase() === state.me.name.toLowerCase() ? el('span', { class: 'muted' }, 'you')
      : el('button', { type: 'button', class: 'danger', onclick: async () => {
          try { await api('/api/users/delete', { method: 'POST', body: { name: u.name } }); await loadUsers(); }
          catch (err) { showError('nu-error', err); }
        } }, 'Remove')))));
}

$('nu-save').addEventListener('click', async () => {
  showError('nu-error', null);
  try {
    await api('/api/users', { method: 'POST', body: { name: $('nu-name').value.trim(), password: $('nu-pass').value, admin: $('nu-admin').checked } });
    $('nu-name').value = $('nu-pass').value = '';
    $('nu-admin').checked = false;
    toast('User saved');
    await loadUsers();
  } catch (err) { showError('nu-error', err); }
});

$('pw-save').addEventListener('click', async () => {
  try {
    await api('/api/password', { method: 'POST', body: { current: $('pw-current').value, new: $('pw-new').value } });
    $('dlg-password').close();
    toast('Password changed. Sign in again.');
    showLogin();
  } catch (err) { showError('pw-error', err); }
});

start();
