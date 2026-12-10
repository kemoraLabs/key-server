/// Página del panel de administración de KEY (solo HTML fijo, sin datos).
/// Los datos se piden al servidor con la clave de administrador.
const String adminPageHtml = r'''<!doctype html>
<html lang="es">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<meta name="robots" content="noindex,nofollow">
<title>KEY · Panel</title>
<style>
:root{--bg:#0a0a0a;--card:#141414;--line:#2a2a2a;--text:#eeeeee;--dim:#9a9a9a;
--gold:#f2bc8c;--goldd:#d9926a;--ok:#5ec98a;--warn:#f0a050;--bad:#e0605a;--green:#00d4aa}
*{box-sizing:border-box}
body{margin:0;background:var(--bg);color:var(--text);font:15px/1.45 system-ui,"Segoe UI",Roboto,sans-serif}
header{display:flex;align-items:center;justify-content:space-between;padding:14px 20px;border-bottom:1px solid var(--line)}
header h1{margin:0;font-size:18px;letter-spacing:1px;color:var(--gold)}
main{max-width:1000px;margin:0 auto;padding:20px 16px 60px}
.card{background:var(--card);border:1px solid var(--line);border-radius:14px;padding:18px;margin-bottom:18px}
h2{margin:0 0 12px;font-size:16px;color:var(--gold)}
label{display:block;font-size:13px;color:var(--dim);margin:10px 0 4px}
input,select{width:100%;padding:10px 12px;border-radius:10px;border:1px solid var(--line);background:#0e0e0e;color:var(--text);font-size:15px}
input:focus,select:focus{outline:none;border-color:var(--gold)}
.row{display:grid;grid-template-columns:repeat(auto-fit,minmax(170px,1fr));gap:12px}
button{cursor:pointer;border:0;border-radius:10px;padding:10px 16px;font-size:14px;font-weight:600;background:var(--gold);color:#141414}
button:hover{background:#ffddb8}
button.ghost{background:transparent;border:1px solid var(--line);color:var(--text)}
button.ghost:hover{border-color:var(--gold);background:transparent}
button.danger{background:transparent;border:1px solid var(--bad);color:var(--bad)}
button.danger:hover{background:var(--bad);color:#fff}
button.small{padding:6px 10px;font-size:12px}
.stats{display:grid;grid-template-columns:repeat(auto-fit,minmax(120px,1fr));gap:12px}
.stat{background:#0e0e0e;border:1px solid var(--line);border-radius:12px;padding:12px}
.stat b{display:block;font-size:24px;color:var(--gold)}
.stat span{font-size:12px;color:var(--dim)}
.wrap{overflow-x:auto}
table{width:100%;border-collapse:collapse;font-size:14px}
th,td{text-align:left;padding:9px 8px;border-bottom:1px solid var(--line);white-space:nowrap}
th{font-size:12px;color:var(--dim);font-weight:600}
td.id{font-family:Consolas,monospace;letter-spacing:.5px}
.badge{display:inline-block;padding:2px 10px;border-radius:99px;font-size:12px;font-weight:700}
.b-gold{background:rgba(242,188,140,.15);color:var(--gold)}
.b-green{background:rgba(0,212,170,.12);color:var(--green)}
.s-active{color:var(--ok)}.s-grace{color:var(--warn)}.s-expired{color:var(--bad)}.s-none{color:var(--dim)}
.actions{display:flex;gap:6px}
#toast{position:fixed;left:50%;bottom:24px;transform:translateX(-50%);padding:12px 18px;border-radius:12px;font-weight:600;display:none;max-width:90%;z-index:9}
#toast.ok{background:var(--ok);color:#06210f}#toast.bad{background:var(--bad);color:#fff}
.hint{font-size:12px;color:var(--dim);margin-top:8px}
.hidden{display:none}
#login{max-width:380px;margin:60px auto}
</style>
</head>
<body>
<header>
  <h1>KEY · PANEL</h1>
  <button id="logout" class="ghost small hidden">Salir</button>
</header>
<main>

<section id="login" class="card">
  <h2>Entrar</h2>
  <form id="lform">
    <label for="lkey">Clave de administrador</label>
    <input id="lkey" type="password" autocomplete="off" autofocus>
    <div style="margin-top:14px"><button type="submit">Entrar</button></div>
    <div class="hint">La clave está en el archivo data\admin_key.txt de tu servidor. No se guarda en esta página: si cierras o recargas, la vuelves a pedir.</div>
  </form>
</section>

<section id="panel" class="hidden">

  <div class="card">
    <div class="stats">
      <div class="stat"><b id="s-total">0</b><span>Cuentas</span></div>
      <div class="stat"><b id="s-green">0</b><span>KEY Green</span></div>
      <div class="stat"><b id="s-active">0</b><span>Gold activas</span></div>
      <div class="stat"><b id="s-grace">0</b><span>Gold en gracia</span></div>
      <div class="stat"><b id="s-expired">0</b><span>Gold vencidas</span></div>
    </div>
  </div>

  <div class="card">
    <h2>Activar o renovar KEY Gold</h2>
    <form id="gform">
      <div class="row">
        <div>
          <label for="fid">ID de la cuenta</label>
          <input id="fid" placeholder="AB-1C2D-3E4F" autocomplete="off" spellcheck="false">
        </div>
        <div>
          <label for="fdur">Duración</label>
          <select id="fdur">
            <option value="183">6 meses (183 días)</option>
            <option value="365">1 año (365 días)</option>
            <option value="custom">Otra (días)</option>
          </select>
        </div>
        <div id="fdays-wrap" class="hidden">
          <label for="fdays">Días</label>
          <input id="fdays" type="number" min="1" max="800" value="30">
        </div>
        <div>
          <label for="fmethod">Forma de pago</label>
          <select id="fmethod">
            <option>USDT</option>
            <option>Efectivo</option>
            <option>Transferencia</option>
            <option>Otro</option>
          </select>
        </div>
        <div>
          <label for="famount">Monto (USD)</label>
          <input id="famount" type="number" min="0" step="0.01" placeholder="250">
        </div>
      </div>
      <label for="fnote">Nota (opcional)</label>
      <input id="fnote" maxlength="200" placeholder="Ej: cliente de Medellín, pagó por WhatsApp">
      <div style="margin-top:14px"><button type="submit">Activar / renovar</button></div>
      <div class="hint">Si la cuenta ya es Gold y está vigente, los días se suman al vencimiento actual. Si está vencida o es Green, cuentan desde hoy. Cada operación queda anotada en el registro de pagos del servidor. La persona debe haber abierto la app con internet al menos una vez para que su ID exista.</div>
    </form>
  </div>

  <div class="card">
    <h2>Cuentas</h2>
    <input id="q" placeholder="Buscar por ID…" autocomplete="off" spellcheck="false" style="margin-bottom:12px">
    <div class="wrap">
      <table>
        <thead><tr><th>ID</th><th>Plan</th><th>Estado</th><th>Vence</th><th>Creada</th><th></th></tr></thead>
        <tbody id="rows"></tbody>
      </table>
    </div>
    <div class="hint" id="more"></div>
  </div>

</section>
</main>
<div id="toast"></div>

<script>
var $ = function (id) { return document.getElementById(id); };
var KEY = null, ACCOUNTS = [], TOTAL = 0, idleTimer = null;

var ERR = {
  unauthorized: 'Clave incorrecta.',
  rate_limited: 'Demasiados intentos. Espera un minuto.',
  unknown_account: 'Ese ID no existe en el servidor. La persona debe abrir la app con internet al menos una vez.',
  not_gold: 'Esa cuenta no es Gold.',
  bad_request: 'Datos no válidos. Revisa el formulario.',
  server_error: 'Error del servidor.'
};
function errText(e) { return ERR[e.message] || ('Error: ' + e.message); }

function toast(msg, kind) {
  var t = $('toast');
  t.textContent = msg;
  t.className = kind;
  t.style.display = 'block';
  clearTimeout(toast.t);
  toast.t = setTimeout(function () { t.style.display = 'none'; }, 4500);
}

function api(method, path, body) {
  var opts = { method: method, headers: { 'x-admin-key': KEY } };
  if (body) {
    opts.headers['content-type'] = 'application/json';
    opts.body = JSON.stringify(body);
  }
  return fetch(path, opts).then(function (r) {
    return r.json().catch(function () { return null; }).then(function (data) {
      if (!r.ok) {
        var e = new Error((data && data.error) || ('http ' + r.status));
        e.status = r.status;
        throw e;
      }
      return data;
    });
  });
}

function fmt(ms) {
  if (!ms) return '—';
  return new Date(ms).toLocaleDateString(undefined, { year: 'numeric', month: 'short', day: 'numeric' });
}

function h(tag, cls, text) {
  var e = document.createElement(tag);
  if (cls) e.className = cls;
  if (text !== undefined) e.textContent = text;
  return e;
}

function phaseInfo(a) {
  if (a.kind !== 'gold') return { cls: 's-none', text: '—' };
  var days = Math.ceil((a.goldUntil - a.now) / 86400000);
  if (a.phase === 'active') return { cls: 's-active', text: 'Activa · ' + days + ' d' };
  if (a.phase === 'grace') return { cls: 's-grace', text: 'En gracia' };
  return { cls: 's-expired', text: 'Vencida' };
}

function render() {
  var green = 0, active = 0, grace = 0, expired = 0;
  ACCOUNTS.forEach(function (a) {
    if (a.kind !== 'gold') { green++; return; }
    if (a.phase === 'active') active++;
    else if (a.phase === 'grace') grace++;
    else expired++;
  });
  $('s-total').textContent = TOTAL;
  $('s-green').textContent = green;
  $('s-active').textContent = active;
  $('s-grace').textContent = grace;
  $('s-expired').textContent = expired;

  var q = $('q').value.trim().toUpperCase();
  var tbody = $('rows');
  tbody.textContent = '';
  var shown = ACCOUNTS.filter(function (a) { return !q || a.id.indexOf(q) !== -1; });

  shown.forEach(function (a) {
    var tr = h('tr');
    tr.appendChild(h('td', 'id', a.id));
    var tdPlan = h('td');
    tdPlan.appendChild(h('span', 'badge ' + (a.kind === 'gold' ? 'b-gold' : 'b-green'),
      a.kind === 'gold' ? 'KEY Gold' : 'KEY Green'));
    tr.appendChild(tdPlan);
    var info = phaseInfo(a);
    tr.appendChild(h('td', info.cls, info.text));
    tr.appendChild(h('td', '', a.kind === 'gold' ? fmt(a.goldUntil) : '—'));
    tr.appendChild(h('td', '', fmt(a.createdAt)));

    var tdAct = h('td');
    var box = h('div', 'actions');
    var renew = h('button', 'ghost small', a.kind === 'gold' ? 'Renovar' : 'Activar Gold');
    renew.addEventListener('click', function () {
      $('fid').value = a.id;
      $('fid').scrollIntoView({ behavior: 'smooth', block: 'center' });
      $('fid').focus();
    });
    box.appendChild(renew);
    if (a.kind === 'gold') {
      var sus = h('button', 'danger small', 'Suspender');
      sus.addEventListener('click', function () { suspend(a.id); });
      box.appendChild(sus);
    }
    tdAct.appendChild(box);
    tr.appendChild(tdAct);
    tbody.appendChild(tr);
  });

  if (!shown.length) {
    var tr0 = h('tr'), td0 = h('td', '', q ? 'Ninguna cuenta coincide.' : 'Todavía no hay cuentas.');
    td0.colSpan = 6;
    tr0.appendChild(td0);
    tbody.appendChild(tr0);
  }
  $('more').textContent = TOTAL > ACCOUNTS.length
    ? 'Se muestran las ' + ACCOUNTS.length + ' cuentas más recientes de ' + TOTAL + '. Usa el buscador o el formulario con el ID exacto.'
    : '';
}

function load() {
  return api('GET', '/admin/accounts').then(function (d) {
    ACCOUNTS = d.accounts;
    TOTAL = d.total;
    render();
  });
}

function showPanel(on) {
  $('login').classList.toggle('hidden', on);
  $('panel').classList.toggle('hidden', !on);
  $('logout').classList.toggle('hidden', !on);
}

function logout(message) {
  KEY = null;
  ACCOUNTS = [];
  $('lkey').value = '';
  showPanel(false);
  clearTimeout(idleTimer);
  if (message) toast(message, 'bad');
}

function touch() {
  if (!KEY) return;
  clearTimeout(idleTimer);
  idleTimer = setTimeout(function () { logout('Sesión cerrada por inactividad.'); }, 10 * 60 * 1000);
}
['click', 'keydown', 'mousemove', 'touchstart'].forEach(function (ev) {
  document.addEventListener(ev, touch, { passive: true });
});

$('lform').addEventListener('submit', function (ev) {
  ev.preventDefault();
  KEY = $('lkey').value.trim();
  if (!KEY) return;
  load().then(function () {
    $('lkey').value = '';
    showPanel(true);
    touch();
  }).catch(function (e) {
    KEY = null;
    toast(errText(e), 'bad');
  });
});

$('logout').addEventListener('click', function () { logout(); });
$('q').addEventListener('input', render);
$('fdur').addEventListener('change', function () {
  $('fdays-wrap').classList.toggle('hidden', $('fdur').value !== 'custom');
});

function handle(e) {
  if (e.status === 401) { logout('La clave ya no es válida. Entra de nuevo.'); return; }
  toast(errText(e), 'bad');
}

$('gform').addEventListener('submit', function (ev) {
  ev.preventDefault();
  var id = $('fid').value.trim().toUpperCase();
  var days = parseInt($('fdur').value === 'custom' ? $('fdays').value : $('fdur').value, 10);
  if (!/^[A-Z0-9]{2}-[A-Z0-9]{4}-[A-Z0-9]{4}$/.test(id)) {
    toast('El ID debe verse así: AB-1C2D-3E4F', 'bad');
    return;
  }
  if (!(days >= 1 && days <= 800)) {
    toast('Los días deben estar entre 1 y 800.', 'bad');
    return;
  }
  var body = { id: id, days: days, method: $('fmethod').value, note: $('fnote').value.trim() };
  var amount = $('famount').value.trim();
  if (amount !== '') body.amountUsd = Number(amount);

  if (!confirm('¿Activar o renovar KEY Gold por ' + days + ' días para ' + id + '?')) return;

  api('POST', '/admin/gold', body).then(function (r) {
    toast('Listo. ' + id + ' es Gold hasta ' + fmt(r.goldUntil) + '.', 'ok');
    $('fid').value = '';
    $('fnote').value = '';
    $('famount').value = '';
    return load();
  }).catch(handle);
});

function suspend(id) {
  if (!confirm('¿Suspender ' + id + '?\n\nQuedará vencida ahora mismo, sin periodo de gracia, y dejará de enviar y recibir. Para reactivarla usa "Renovar".')) return;
  api('POST', '/admin/suspend', { id: id }).then(function () {
    toast(id + ' fue suspendida.', 'ok');
    return load();
  }).catch(handle);
}
</script>
</body>
</html>
''';

