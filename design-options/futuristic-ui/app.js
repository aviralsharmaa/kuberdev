/* Goldfish prototype shell: routing, pages, search, terminal, add-cluster flow. Design review only. */
(function () {
  'use strict';
  const GF = window.GF, esc = GF.esc;
  const el = (id) => document.getElementById(id);
  const S = { c: GF.clusters[0].id, ns: 'all', route: 'overview', sub: '', filter: {}, term: false };
  const cur = () => GF.byCluster(S.c);
  const inNs = (x) => S.ns === 'all' || x.ns === S.ns;
  const sevOf = (a) => GF.worst(...a.map((x) => x.sev || 'ok'));
  const RES = [['pods', 'Pods'], ['nodes', 'Nodes'], ['namespaces', 'Namespaces'], ['network', 'Network'], ['configmaps', 'ConfigMaps'],
    ['secrets', 'Secrets'], ['events', 'Events'], ['storage', 'Storage'], ['autoscaling', 'Autoscaling'], ['workloads', 'Workloads']];
  const AWS = [['lb', 'Load balancers'], ['tg', 'Target groups'], ['acm', 'Certificates'], ['net', 'VPC · subnets'], ['dns', 'Route 53']];

  function go(path, opts) {
    const q = Object.keys(opts || {}).filter((k) => opts[k] != null).map((k) => k + '=' + encodeURIComponent(opts[k])).join('&');
    const h = '#/' + path + (q ? '?' + q : '');
    if (location.hash !== h) location.hash = h; else render();
  }
  const here = () => go(S.route + '/' + S.sub);
  GF.go = go;

  function toast(msg) {
    const t = el('toast');
    t.textContent = msg; t.classList.add('show');
    clearTimeout(toast.t); toast.t = setTimeout(() => t.classList.remove('show'), 2400);
  }
  function copy(text) {
    const done = () => toast('Copied · ' + text);
    const legacy = () => {
      const a = document.createElement('textarea');
      a.value = text; a.style.position = 'fixed'; a.style.opacity = '0';
      document.body.appendChild(a); a.select();
      try { document.execCommand('copy'); } catch (e) { /* clipboard blocked */ }
      a.remove(); done();
    };
    if (navigator.clipboard && window.isSecureContext) navigator.clipboard.writeText(text).then(done, legacy); else legacy();
  }

  const awsCount = (c, k) => ({ lb: c.albs.length, tg: c.ing.reduce((s, i) => s + i.paths.filter((p) => p.tg).length, 0), acm: c.certs.length, net: c.subnets.length, dns: c.dns.length }[k]);
  function rail() {
    const c = cur(), F = GF.flat(c), r = S.route, s = S.sub, n = (a) => a.filter(inNs), ev = n(c.events).filter((e) => e.type === 'Warning');
    const cnt = { pods: [n(F.pods).length, sevOf(n(F.pods))], nodes: [F.nodes.length, sevOf(F.nodes)], namespaces: [n(F.nss).length, sevOf(n(F.nss))],
      network: [n(F.svcs).length + n(F.ings).length, sevOf(n(F.ings))], configmaps: [n(F.cms).length], secrets: [n(F.secs).length], events: [ev.length, ev.length ? 'warn' : 'ok'],
      storage: [n(F.pvcs).length, sevOf(n(F.pvcs))], autoscaling: [n(F.hpas).length + n(F.vpas).length, sevOf(n(F.hpas))], workloads: [n(F.wls).length, sevOf(n(F.wls))] };
    const sec = (ix, label, route, subs) => `<div class="sec"><button class="sec-h${r === route ? ' on' : ''}" data-nav="${route}${subs ? '/' + subs[0][0] : ''}" title="${label}"><span class="ix">${ix}</span><span class="tx">${label}</span></button>
      ${(subs || []).map(([k, l, num, sv]) => `<button class="sub${r === route && s === k ? ' on' : ''}" data-nav="${route}/${k}"><span>${l}</span>${num != null ? `<span class="c ${sv && sv !== 'ok' ? sv : ''}">${num}</span>` : ''}</button>`).join('')}</div>`;
    const isev = c.issues.length ? sevOf(c.issues) : 'ok';
    el('rail').innerHTML = sec('01', 'Overview', 'overview') + sec('02', 'Resources', 'resources', RES.map(([k, l]) => [k, l].concat(cnt[k]))) +
      sec('03', 'Topology', 'topology', [['chain', 'Chain', c.issues.length, isev], ['compare', 'Compare clusters', GF.clusters.length]]) +
      sec('04', 'AWS', 'aws', AWS.map(([k, l]) => [k, l, awsCount(c, k)])) +
      sec('05', 'Clusters', 'clusters', [['sources', 'Sources', GF.clusters.length]]) +
      `<button class="sub" data-add="1"><span>+ Add cluster</span></button>
      <div class="rail-foot"><div class="tx"><b>kubectl</b> v1.30.2 <span class="ok">· found</span></div><div class="tx"><b>aws</b> 2.17.9 <span class="ok">· found</span></div>
      <div class="tx">read-only unless you confirm</div><button class="collapse" data-railmin="1">${el('app').classList.contains('rail-min') ? '»' : '« Collapse'}</button></div>`;
  }

  function top() {
    const c = cur(), sev = c.issues.length ? sevOf(c.issues) : 'ok';
    el('ctxBtn').innerHTML = `<span class="st ${sev === 'ok' ? '' : sev}"></span><span class="nm">${esc(c.name)}</span><span class="meta">${esc(c.provider)} ${esc(c.version)} · ${esc(c.region)}</span><span class="car">▾</span>`;
    const sel = el('nsSel');
    sel.innerHTML = '<option value="all">all namespaces</option>' + c.ns.map((n) => `<option value="${esc(n.n)}">${esc(n.n)}</option>`).join('');
    sel.value = S.ns;
  }
  function openMenu() {
    const m = el('ctxMenu'), b = el('ctxBtn').getBoundingClientRect();
    m.style.left = b.left + 'px'; m.style.top = b.bottom + 4 + 'px';
    m.innerHTML = GF.clusters.map((c, i) => {
      const sev = c.issues.length ? sevOf(c.issues) : 'ok';
      return `<button class="mi${c.id === S.c ? ' on' : ''}" data-cluster="${esc(c.id)}"><span class="st ${sev === 'ok' ? '' : sev}"></span><span><div class="nm">${esc(c.name)}</div>
        <div class="mt">${esc(c.provider)} ${esc(c.version)} · ${esc(c.region)} · ${esc(c.source)}</div></span><span class="kbd">${i < 9 ? '⌘' + (i + 1) : ''}</span></button>`;
    }).join('') + `<div class="msep"></div><button class="mi" data-add="1"><span>+</span><span><div class="nm">Add cluster</div><div class="mt">scan, kubeconfig file, or EKS discovery</div></span><span></span></button>
      <button class="mi" data-nav="clusters/sources"><span>≡</span><span><div class="nm">Manage sources</div><div class="mt">paths and context names only</div></span><span></span></button>`;
    m.hidden = false;
  }
  function switchCluster(id, quiet) {
    if (!GF.clusters.some((c) => c.id === id)) return;
    S.c = id;
    if (S.ns !== 'all' && !cur().ns.some((n) => n.n === S.ns)) S.ns = 'all';
    el('ctxMenu').hidden = true;
    toast('Context → ' + cur().name);
    if (!quiet) here();
  }

  function render() {
    const [path, query] = location.hash.replace(/^#\/?/, '').split('?');
    const parts = (path || 'overview').split('/'), o = {};
    (query || '').split('&').filter(Boolean).forEach((kv) => { const i = kv.indexOf('='); o[kv.slice(0, i)] = decodeURIComponent(kv.slice(i + 1)); });
    const defs = { resources: 'pods', topology: 'chain', aws: 'lb', clusters: 'sources' };
    S.route = ['overview', 'resources', 'topology', 'aws', 'clusters'].indexOf(parts[0]) >= 0 ? parts[0] : 'overview';
    S.sub = parts[1] || defs[S.route] || '';
    if (S.route === 'resources' && !RES.some(([k]) => k === S.sub)) S.sub = 'pods';
    if (S.route === 'aws' && !AWS.some(([k]) => k === S.sub)) S.sub = 'lb';
    if (S.route === 'topology' && S.sub !== 'compare') S.sub = 'chain';
    top(); rail();
    const m = el('page');
    m.className = 'page' + (S.route === 'topology' ? ' full' : '');
    m.scrollTop = 0;
    if (S.route === 'overview') pOverview(m);
    else if (S.route === 'resources') pResources(m);
    else if (S.route === 'topology') { if (S.sub === 'compare') GF.Topo.renderCompare(m); else openChain(m, o); }
    else if (S.route === 'aws') pAws(m);
    else pClusters(m);
  }
  function openChain(m, o) {
    const c = cur(), iss = o.issue && c.issues.find((i) => i.id === o.issue), need = o.focus || (iss && iss.root);
    if (need && S.ns !== 'all' && !GF.buildChain(c, S.ns).byId[need]) { S.ns = 'all'; top(); rail(); toast('Scope widened to all namespaces to reach the object'); }
    GF.Topo.render(m, { c, scope: S.ns, focus: o.focus, issue: o.issue, stage: o.stage });
    if (o.focus && !GF.Topo.G.byId[o.focus]) toast('Not part of the chain yet: ' + o.focus.split(':').slice(1).join(':'));
  }

  const ph = (crumb, title, small, actions) => `<div class="ph"><div><div class="crumb">${crumb}</div><div class="h1">${title}${small ? `<small>${small}</small>` : ''}</div></div><div class="ph-actions">${actions || ''}</div></div>`;
  const st = (sev, text) => `<span class="st ${sev === 'ok' ? '' : sev}">${esc(text)}</span>`;
  const bar = (v) => `<span class="bar ${GF.pct(v)}">${Array.from({ length: 10 }, (_, i) => `<i class="${i < Math.round(v / 10) ? 'on' : ''}"></i>`).join('')}</span>`;
  const kpi = (label, v, d, sev) => `<div class="kpi"><div class="lbl">${label}</div><div class="v${sev ? ' t-' + sev : ''}">${v}</div><div class="d">${d}</div></div>`;
  function ring(label, v, sub) {
    const N = 60, on = v == null ? 0 : Math.round((v / 100) * N), sev = v == null ? 'ok' : GF.pct(v);
    let t = '';
    for (let i = 0; i < N; i++) {
      const a = (i / N) * Math.PI * 2 - Math.PI / 2, r0 = i === 45 ? 34 : 41, f = (r) => [(56 + Math.cos(a) * r).toFixed(1), (56 + Math.sin(a) * r).toFixed(1)];
      const [x0, y0] = f(r0), [x1, y1] = f(52);
      t += `<line x1="${x0}" y1="${y0}" x2="${x1}" y2="${y1}" class="${i === 45 ? 'th' : i < on ? 'on ' + sev : ''}"/>`;
    }
    const tag = v == null ? '<span class="st unk">no data</span>' : sev === 'ok' ? '<span class="st">below the 75% line</span>' : st(sev, sev === 'crit' ? 'above 90%' : 'above the 75% line');
    return `<div class="ring"><svg viewBox="0 0 112 112">${t}<text x="56" y="64" text-anchor="middle">${v == null ? '—' : v}</text><text class="u" x="56" y="78" text-anchor="middle">${v == null ? '' : 'PERCENT'}</text></svg>
      <div><div class="rl">${label}</div><div class="rs">${sub}</div><div class="rs">${tag}</div></div></div>`;
  }

  const PFX = { ns: 'ns', wl: 'workload', pod: 'pod', svc: 'svc', eps: 'eps', ing: 'ingress', tg: 'tg', rule: 'rule', alb: 'alb', dns: 'dns', node: 'node', subnet: 'subnet', vpc: 'vpc', hpa: 'hpa', cert: 'acm', cm: 'cm', secret: 'secret', pvc: 'pvc', waf: 'waf' };
  function pOverview(m) {
    const c = cur(), F = GF.flat(c), u = c.usage;
    const ready = F.pods.filter((p) => p.sev === 'ok').length, rs = F.pods.reduce((s, p) => s + p.rs, 0), oom = F.pods.filter((p) => p.why === 'OOMKilled').length;
    const crit = c.issues.filter((i) => i.sev === 'crit').length, warn = c.issues.length - crit, hot = F.nodes.filter((n) => n.sev !== 'ok').length;
    const tgs = c.ing.reduce((a, i) => a.concat(i.paths.map((p) => p.tg).filter(Boolean)), []);
    const tOk = tgs.reduce((s, t) => s + t.ok, 0), tTot = tgs.reduce((s, t) => s + t.tot, 0);
    const chain = (i) => i.path.map((id) => { const k = PFX[id.split(':')[0]] || id.split(':')[0]; return id === i.root ? `<b>${k}</b>` : k; }).join(' › ');
    const signals = c.issues.slice().sort((a, b) => (a.sev === b.sev ? 0 : a.sev === 'crit' ? -1 : 1)).map((i) => `<div class="sg" data-go-issue="${i.id}">
      <span><span class="pill ${i.sev}">${GF.SEV[i.sev]}</span></span><div style="min-width:0"><div class="tt">${esc(i.title)}</div><div class="pp">${chain(i)}</div></div><span class="go">Trace in chain →</span></div>`).join('');
    m.innerHTML = ph('01 / <b>Overview</b>', esc(c.name), `${esc(c.provider)} ${esc(c.version)} · ${esc(c.region)} · account ${esc(c.account)} · ${esc(c.source)}`, '<button class="btn" data-nav="topology/chain">Open chain →</button>') +
      `<div class="hair kpis">${kpi('Nodes', c.nodes.length, hot ? `${hot} above the 75% line` : 'all below 75%', hot ? 'warn' : '')}
      ${kpi('Pods ready', `${ready}<small>/${F.pods.length}</small>`, F.pods.length - ready ? `${F.pods.length - ready} not ready` : 'all ready', F.pods.length - ready ? 'crit' : '')}
      ${kpi('Restarts · 24h', rs, oom ? `${oom} OOMKilled container${oom > 1 ? 's' : ''}` : 'no OOMKilled', oom ? 'crit' : '')}
      ${kpi('Targets healthy', tTot ? `${tOk}<small>/${tTot}</small>` : '—', tTot ? 'ALB target groups' : 'no load balancers', tOk < tTot ? 'warn' : '')}
      ${kpi('Issue paths', c.issues.length, `${crit} failing · ${warn} degraded`, crit ? 'crit' : warn ? 'warn' : '')}</div>
      <div class="h2">Capacity · alert line 75%</div><div class="hair rings">${ring('CPU requests', u.cpu, 'requests ÷ allocatable')}${ring('Memory requests', u.mem, 'requests ÷ allocatable')}
      ${ring('Pod density', u.pods, 'pods ÷ max pods per node')}${ring('Subnet IPs', c.vpc ? u.ips : null, c.vpc ? 'VPC CNI addresses in use' : 'not an EKS cluster')}</div>
      <div class="h2">Signals · each one traces into the chain</div><div class="hair signals">${signals || `<div class="sg"><span><span class="pill ok">Nominal</span></span><div class="tt">No issue paths in ${esc(c.name)}. Every evidence-backed link is nominal.</div><span></span></div>`}</div>
      <div class="h2">Clusters · ${GF.clusters.length} registered</div><div class="hair cl-strip">${GF.clusters.map((x) => {
        const sev = x.issues.length ? sevOf(x.issues) : 'ok', f = GF.flat(x);
        return `<div class="clc${x.id === S.c ? ' on' : ''}" data-cluster="${esc(x.id)}">${st(sev, sev === 'ok' ? 'nominal' : x.issues.length + ' issue paths')}<div class="nm">${esc(x.name)}</div>
          <div class="mt">${esc(x.provider)} ${esc(x.version)} · ${esc(x.region)}</div><div class="mt">${x.nodes.length} nodes · ${f.pods.length} pods · ${x.albs.length} ALB</div></div>`;
      }).join('')}</div>`;
  }

  const mi = (s) => (/Gi$/.test(s) ? parseFloat(s) * 1024 : parseFloat(s));
  const C = (h, f, o) => Object.assign({ h, f }, o || {});
  const M = { cls: 'm' }, MR = { cls: 'm', r: 1 };
  const NAME = (h) => C(h || 'Name', (r) => esc(r.n), { cls: 'name' });
  const NS = C('Namespace', (r) => esc(r.ns), M);
  const fwd = (r) => { const cmd = `kubectl -n ${r.ns} port-forward svc/${r.n} ${r.port < 1024 ? 8000 + r.port : r.port}:${r.port}`; return `<button class="copy" data-copy="${esc(cmd)}"><code>${esc(cmd)}</code><em>Copy</em></button>`; };
  const RDEF = {
    pods: (F) => ({ rows: F.pods.filter(inNs), cols: [NAME(), NS, C('Status', (r) => st(r.sev, r.st + (r.why ? ' · ' + r.why : ''))), C('Restarts', (r) => r.rs, MR), C('CPU', (r) => r.cpu + 'm', MR),
      C('Memory / limit', (r) => bar(Math.round((r.mem / mi(r.lim.mem)) * 100)) + `${r.mem}Mi / ${esc(r.lim.mem)}`, M), C('Node', (r) => esc(r.node), M), C('Age', (r) => r.age, M)] }),
    nodes: (F) => ({ all: 1, rows: F.nodes, cols: [NAME(), C('Zone', (r) => esc(r.az), M), C('Instance', (r) => esc(r.type), M), C('CPU', (r) => bar(r.cpu) + r.cpu + '%', M),
      C('Memory', (r) => bar(r.mem) + r.mem + '%', M), C('Pods', (r) => r.pods + ' / ' + r.cap, MR), C('Condition', (r) => st(r.sev, r.cond || 'Ready')), C('Age', (r) => r.age, M)] }),
    namespaces: (F) => ({ rows: F.nss.filter((x) => S.ns === 'all' || x.n === S.ns), cols: [NAME(), C('Status', (r) => st(r.sev, r.bad ? r.bad + ' pod not ready' : 'Active')), C('Workloads', (r) => r.wl, MR),
      C('Pods', (r) => r.pods, MR), C('Issue paths', (r) => r.alerts || '—', MR), C('Age', (r) => r.age, M)] }),
    network: (F) => ({ rows: F.svcs.filter(inNs), cols: [NAME('Service'), NS, C('Type', (r) => esc(r.type), M), C('Cluster IP', (r) => esc(r.ip), M), C('Ports', (r) => `${r.port} → ${r.tp}`, M),
      C('Endpoints', (r) => st(r.sev, `${r.ready}/${r.tot} ready`)), C('Port-forward', fwd)],
      after: { title: 'Ingresses', rows: F.ings.filter(inNs), cols: [NAME('Ingress'), NS, C('Host', (r) => esc(r.host), M), C('Paths', (r) => esc(r.paths.map((p) => `${p.p} → ${p.svc}:${p.port}`).join(' · ')), M),
        C('Load balancer', (r) => esc(r.alb), M), C('Status', (r) => st(r.sev, r.missing.length ? r.missing.map((p) => p.svc).join(', ') + ' not found' : 'Reconciled'))] } }),
    configmaps: (F) => ({ rows: F.cms.filter(inNs), cols: [NAME(), NS, C('Keys', (r) => r.keys, MR), C('Used by', (r) => esc(r.used), M)] }),
    secrets: (F) => ({ note: 'Metadata only. Goldfish lists names, types, and key counts. It never reads, decodes, or shows secret values.', rows: F.secs.filter(inNs),
      cols: [NAME(), NS, C('Type', (r) => esc(r.type), M), C('Keys', (r) => r.keys, MR), C('Used by', (r) => esc(r.used), M), C('Values', () => '<span class="faint">— not read</span>', M)] }),
    events: (F, c) => ({ rows: c.events.filter((e) => S.ns === 'all' || e.ns === S.ns).map((e) => Object.assign({}, e, { n: e.obj, sev: e.reason === 'OOMKilled' ? 'crit' : e.type === 'Warning' ? 'warn' : 'ok' })),
      cols: [C('Age', (r) => r.t, M), C('Type', (r) => st(r.sev, r.type)), C('Reason', (r) => esc(r.reason), { cls: 'name' }), C('Object', (r) => esc(r.obj), M), C('Namespace', (r) => esc(r.ns || '—'), M), C('Message', (r) => esc(r.msg), { cls: 'wrap' })] }),
    storage: (F) => ({ rows: F.pvcs.filter(inNs), cols: [NAME('Claim'), NS, C('Status', (r) => st(r.sev, r.st)), C('Capacity', (r) => esc(r.size), M), C('Class', (r) => esc(r.cls), M), C('Volume', (r) => esc(r.vol), M), C('Used by', (r) => esc(r.used), M)] }),
    autoscaling: (F) => ({ rows: F.hpas.filter(inNs), cols: [NAME('HPA'), NS, C('Target', (r) => esc(r.target), M), C('Replicas', (r) => `${r.cur} <span class="faint">(${r.min}–${r.max})</span>`, M),
      C('Metric', (r) => bar(r.v) + `${r.m} ${r.v}% / ${r.t}%`, M), C('State', (r) => st(r.sev, r.sev === 'ok' ? 'Scaling' : 'At max replicas'))],
      after: { title: 'Vertical Pod Autoscaler', rows: F.vpas.filter(inNs), cols: [NAME('VPA'), NS, C('Target', (r) => esc(r.target), M), C('Mode', (r) => esc(r.mode), M),
        C('Recommendation', (r) => esc(r.rec), M), C('Current limits', (r) => `cpu ${esc(r.lim.cpu)} · mem ${esc(r.lim.mem)}`, M)] } }),
    workloads: (F) => ({ rows: F.wls.filter(inNs), cols: [NAME(), C('Kind', (r) => esc(r.k), M), NS, C('Ready', (r) => st(r.sev, `${r.ready}/${r.rep}`)), C('Image', (r) => esc(r.img), M), C('Strategy', (r) => esc(r.strat), M), C('Age', (r) => r.age, M)] }),
  };

  function table(cols, rows) {
    if (!rows.length) return `<div class="empty">Nothing here for ${S.ns === 'all' ? 'all namespaces' : 'ns/' + esc(S.ns)}.</div>`;
    return `<table class="tbl"><thead><tr>${cols.map((c) => `<th class="${c.r ? 'r' : ''}">${c.h}</th>`).join('')}<th></th></tr></thead><tbody>${rows.map((r) =>
      `<tr class="${r.id ? 'row' : ''} ${r.sev && r.sev !== 'ok' ? r.sev : ''}"${r.id ? ` data-trace="${esc(r.id)}"` : ''}>${cols.map((c) => `<td class="${c.cls || ''}${c.r ? ' r' : ''}">${c.f(r)}</td>`).join('')}
      <td class="r">${r.id ? '<span class="go">Trace →</span>' : ''}</td></tr>`).join('')}</tbody></table>`;
  }
  function pResources(m) {
    const label = RES.find(([k]) => k === S.sub)[1];
    m.innerHTML = ph(`02 / Resources / <b>${label}</b>`, label, `${S.ns === 'all' ? 'all namespaces' : 'ns/' + esc(S.ns)} · click a row to trace it in the chain`) +
      `<div id="rnote"></div><div class="toolbar"><input class="filter" id="rq" placeholder="Filter ${label.toLowerCase()}" value="${esc(S.filter[S.sub] || '')}" spellcheck="false"><span class="mono faint" id="rcount" style="font-size:11px"></span></div><div id="rbox"></div>`;
    el('rq').addEventListener('input', (e) => { S.filter[S.sub] = e.target.value; drawRes(); });
    drawRes();
  }
  function drawRes() {
    const c = cur(), d = RDEF[S.sub](GF.flat(c), c), q = (S.filter[S.sub] || '').toLowerCase().trim();
    const f = (rows) => rows.filter((r) => !q || q.split(/\s+/).every((w) => [r.n, r.ns, r.st, r.why, r.reason, r.msg, r.node, r.type, r.host, r.img].join(' ').toLowerCase().indexOf(w) >= 0));
    const rows = f(d.rows);
    el('rnote').innerHTML = d.note ? `<div class="note"><b>PRIVACY</b><span>${d.note}</span></div>` : '';
    el('rcount').textContent = `${rows.length} of ${d.rows.length}${d.all ? ' · cluster-scoped' : ''}`;
    el('rbox').innerHTML = table(d.cols, rows) + (d.after ? `<div class="h2">${d.after.title}</div>` + table(d.after.cols, f(d.after.rows)) : '');
  }

  function pAws(m) {
    const c = cur(), lab = AWS.find(([k]) => k === S.sub);
    const head = ph(`04 / AWS / <b>${lab[1]}</b>`, lab[1], `${esc(c.region)} · account ${esc(c.account)} · read through your AWS CLI profile`);
    if (!c.vpc && !c.albs.length) { m.innerHTML = head + `<div class="empty">${esc(c.name)} is a ${esc(c.provider)} cluster. AWS context appears for EKS clusters only.</div>`; return; }
    const tgs = c.ing.reduce((a, i) => a.concat(i.paths.filter((p) => p.tg).map((p) => Object.assign({}, p.tg, { id: 'tg:' + p.tg.n, ing: i.n, ns: i.ns, sev: p.tg.ok === p.tg.tot ? 'ok' : 'warn' }))), []);
    const V = {
      lb: () => table([NAME('Load balancer'), C('Scheme', (r) => esc(r.scheme), M), C('DNS name', (r) => esc(r.dns), M), C('Listeners', (r) => esc(r.listeners), M), C('Certificate', (r) => esc(r.cert), M),
        C('WAF', (r) => esc(r.waf), M), C('Security group', (r) => esc(r.sg), M), C('Ingress group', (r) => esc(r.group), M)], c.albs.map((a) => Object.assign({}, a, { id: 'alb:' + a.n }))),
      tg: () => table([NAME('Target group'), C('Ingress', (r) => esc(r.ns + '/' + r.ing), M), C('Target type', (r) => esc(r.type), M), C('Port', (r) => r.port, MR), C('Health', (r) => st(r.sev, `${r.ok}/${r.tot} healthy`))], tgs),
      acm: () => table([NAME('Domain'), C('Status', (r) => esc(r.status), M), C('Expires', (r) => st(r.days < 7 ? 'crit' : r.days < 30 ? 'warn' : 'ok', `in ${r.days} days`)), C('Renewal', (r) => esc(r.renewal), M), C('In use by', (r) => esc(r.used), M)],
        c.certs.map((x) => Object.assign({}, x, { n: x.d, id: x.used !== '—' ? 'cert:' + x.d : null, sev: x.days < 7 ? 'crit' : x.days < 30 ? 'warn' : 'ok' }))),
      net: () => `<div class="note"><b>VPC</b><span>${esc(c.vpc.id)} · ${esc(c.vpc.cidr)} · ${c.subnets.length} subnets in ${esc(c.region)}</span></div>` +
        table([NAME('Subnet'), C('CIDR', (r) => esc(r.cidr), M), C('Zone', (r) => esc(r.az), M), C('IP use', (r) => { const v = Math.round((1 - r.free / r.total) * 100); return bar(v) + `${v}% · ${r.free} free`; }, M)],
          c.subnets.map((s) => Object.assign({}, s, { n: s.id, id: 'subnet:' + s.id, sev: s.free < 32 ? 'warn' : 'ok' }))) +
        `<div class="h2">Security groups</div>` + table([C('Group', (r) => esc(r.gid), { cls: 'name' }), C('Name', (r) => esc(r.n), M), C('Rules', (r) => esc(r.rules), M), C('Attached to', (r) => esc(r.used), M)],
          c.sgs.map((g) => Object.assign({}, g, { id: null, gid: g.id, n: g.name }))),
      dns: () => table([NAME('Record'), C('Type', (r) => esc(r.type), M), C('Zone', (r) => esc(r.zone), M), C('Alias target', (r) => esc(r.alb), M)], c.dns.map((d) => Object.assign({}, d, { id: 'dns:' + d.n }))),
    };
    m.innerHTML = head + '<div class="note"><b>OWNERSHIP</b><span>AWS objects are listed here only. Trace opens the same object inside the Kubernetes chain, so nothing is shown twice.</span></div>' + V[S.sub]();
  }

  function pClusters(m) {
    const srcs = {};
    GF.clusters.forEach((c) => { (srcs[c.source] = srcs[c.source] || []).push(c.name); });
    const origin = (p) => (p === '~/.kube/config' ? 'default' : p.indexOf('Downloads') >= 0 ? 'picked file' : p === 'generated in memory' ? 'EKS discovery' : '$KUBECONFIG');
    m.innerHTML = ph('05 / Clusters / <b>Sources</b>', 'Clusters', `${GF.clusters.length} contexts from ${Object.keys(srcs).length} sources`, '<button class="btn pri" data-add="1">+ Add cluster</button>') +
      '<div class="note"><b>REFERENCES</b><span>Goldfish stores kubeconfig file paths and context names only. It never copies tokens, certificates, or keys, and it never edits your kubeconfig files.</span></div>' +
      `<table class="tbl"><thead><tr><th>Context</th><th>Provider</th><th>Region</th><th>Source file</th><th>Auth</th><th>State</th><th></th></tr></thead><tbody>${GF.clusters.map((c) =>
        `<tr><td class="name m">${esc(c.name)}</td><td class="m">${esc(c.provider)} ${esc(c.version)}</td><td class="m">${esc(c.region)}</td><td class="m">${esc(c.source)}</td><td class="m">${esc(c.auth)}</td>
        <td>${c.id === S.c ? '<span class="pill sig">Active</span>' : st('ok', c.added ? 'Added · reachable' : 'Reachable')}</td><td class="r">${c.id === S.c ? '' : `<button class="btn sm" data-cluster="${esc(c.id)}">Set active</button>`}</td></tr>`).join('')}</tbody></table>
      <div class="h2">Kubeconfig sources</div><table class="tbl"><thead><tr><th>Path</th><th>Origin</th><th>Contexts</th><th>Watch</th></tr></thead><tbody>${Object.keys(srcs).map((p) =>
        `<tr><td class="m name">${esc(p)}</td><td class="m">${origin(p)}</td><td class="m">${esc(srcs[p].join(', '))}</td><td class="m">${p === 'generated in memory' ? '—' : 'on change · read-only'}</td></tr>`).join('')}</tbody></table>`;
  }

  /* ---------- add cluster ---------- */
  const ADD = { step: 0, src: 'scan', pick: {}, res: {} };
  const known = (x) => GF.clusters.find((c) => c.name === x.ctx);
  const status = (x) => (known(x) ? (x.exists === 'conflict' ? 'conflict' : 'same') : 'new');
  const uniq = (n) => { let k = 2; while (GF.clusters.some((c) => c.id === n + '-' + k)) k++; return n + '-' + k; };
  function openAdd() { Object.assign(ADD, { step: 0, src: 'scan', pick: {}, res: {} }); el('ctxMenu').hidden = true; el('addOv').classList.add('open'); drawAdd(); }
  const closeAdd = () => el('addOv').classList.remove('open');
  function drawAdd() {
    const d = GF.discover[ADD.src], cx = d.contexts, picked = cx.filter((x, i) => ADD.pick[i] && status(x) !== 'same' && !(status(x) === 'conflict' && ADD.res[i] === 'skip'));
    let body;
    if (ADD.step === 0) {
      body = [['scan', 'Scan default locations', 'Reads ~/.kube/config and every file listed in $KUBECONFIG. Nothing is copied.'],
        ['file', 'Choose a kubeconfig file', 'Opens the macOS file picker. Goldfish keeps the path and watches the file for changes.'],
        ['eks', 'Discover EKS clusters', 'Runs aws eks list-clusters with your AWS profiles and builds contexts in memory, like aws eks update-kubeconfig --dry-run.']]
        .map(([k, t, ds]) => `<button class="opt${ADD.src === k ? ' on' : ''}" data-src="${k}"><span class="rd"></span><span><div class="ot">${t}</div><div class="od">${ds}</div></span></button>`).join('');
    } else if (ADD.step === 1) {
      body = `<div class="mono dim" style="font-size:11px;margin-bottom:10px">${esc(d.label)} · ${cx.length} contexts found</div><table class="tbl"><thead><tr><th></th><th>Context · file</th><th>Server · auth</th><th>Result</th></tr></thead><tbody>${cx.map((x, i) => {
        const s = status(x);
        const res = s === 'same' ? '<span class="faint">already added · identical</span>' : s === 'new' ? st('ok', 'new') :
          `<span class="st warn">name taken</span> <select class="mini-sel" data-res="${i}">${[['rename', 'rename to ' + uniq(x.ctx)], ['skip', 'skip'], ['replace', 'replace reference']].map(([v, l]) => `<option value="${v}"${ADD.res[i] === v ? ' selected' : ''}>${l}</option>`).join('')}</select>`;
        return `<tr><td><input type="checkbox" class="chk" data-pick="${i}"${ADD.pick[i] ? ' checked' : ''}${s === 'same' ? ' disabled' : ''}></td><td class="m name">${esc(x.ctx)}<span class="sub2">${esc(x.file)}</span></td>
          <td class="m">${esc(x.server)}<span class="sub2">${esc(x.auth)}</span></td><td style="min-width:230px">${res}</td></tr>`;
      }).join('')}</tbody></table>`;
    } else {
      body = `<div class="kv" style="padding:0 0 14px"><dt>Source</dt><dd>${esc(d.label)}</dd>${picked.map((x) => { const i = cx.indexOf(x), s = status(x); return `<dt>${s === 'conflict' && ADD.res[i] === 'replace' ? 'Replace' : 'Add'}</dt><dd>${esc(s === 'conflict' && ADD.res[i] === 'rename' ? uniq(x.ctx) : x.ctx)} · ${esc(x.file)}</dd>`; }).join('') || '<dt>Add</dt><dd>nothing selected</dd>'}
        <dt>Stored</dt><dd>file path, context name, display name</dd><dt>Never stored</dt><dd>tokens, client certificates, private keys, exec plugin output</dd></div>
        <div class="note" style="margin:0"><b>READ-ONLY</b><span>Your kubeconfig files are not modified. Authentication keeps running through kubectl and the AWS CLI on your machine.</span></div>`;
    }
    const steps = ['01 Source', '02 Preview contexts', '03 Confirm'];
    el('addDlg').innerHTML = `<div class="mh"><div><div class="crumb">05 / Clusters / <b>Add</b></div><div class="h1">Add cluster</div></div><button class="btn sm ghost" data-addx="1">✕</button></div>
      <div class="steps">${steps.map((s, i) => `<div class="step${i === ADD.step ? ' on' : i < ADD.step ? ' done' : ''}">${s}</div>`).join('')}</div><div class="mb">${body}</div>
      <div class="mf"><button class="btn ghost" data-addx="1">Cancel</button><span style="display:flex;gap:8px">${ADD.step ? '<button class="btn" data-addstep="-1">Back</button>' : ''}
      ${ADD.step < 2 ? '<button class="btn pri" data-addstep="1">Next →</button>' : `<button class="btn pri" data-addfin="1"${picked.length ? '' : ' disabled'}>Add ${picked.length} context${picked.length === 1 ? '' : 's'}</button>`}</span></div>`;
  }
  function finishAdd() {
    const d = GF.discover[ADD.src];
    let added = 0, replaced = 0;
    d.contexts.forEach((x, i) => {
      const s = status(x);
      if (!ADD.pick[i] || s === 'same') return;
      if (s === 'conflict' && ADD.res[i] === 'skip') return;
      if (s === 'conflict' && ADD.res[i] === 'replace') { known(x).source = x.file; replaced++; return; }
      const name = s === 'conflict' ? uniq(x.ctx) : x.ctx;
      GF.clusters.push(GF.makeLite(x, { id: name, name, region: x.region }));
      added++;
    });
    closeAdd();
    toast(`${added} added · ${replaced} replaced · references only`);
    go('clusters/sources');
  }
  el('addDlg').addEventListener('click', (e) => {
    const b = e.target.closest('[data-src],[data-addstep],[data-addfin],[data-addx]');
    if (!b) return;
    if (b.dataset.src) { ADD.src = b.dataset.src; drawAdd(); }
    else if (b.dataset.addx) closeAdd();
    else if (b.dataset.addfin) finishAdd();
    else {
      ADD.step = GF.clamp(ADD.step + +b.dataset.addstep, 0, 2);
      if (ADD.step === 1 && b.dataset.addstep === '1') { ADD.pick = {}; ADD.res = {}; GF.discover[ADD.src].contexts.forEach((x, i) => { ADD.pick[i] = status(x) !== 'same'; ADD.res[i] = 'rename'; }); }
      drawAdd();
    }
  });
  el('addDlg').addEventListener('change', (e) => {
    const t = e.target;
    if (t.dataset.pick) ADD.pick[t.dataset.pick] = t.checked;
    if (t.dataset.res) ADD.res[t.dataset.res] = t.value;
  });

  /* ---------- search ---------- */
  const SR = { items: [], hits: [], i: 0 };
  function searchIndex() {
    const c = cur(), G = GF.buildChain(c, 'all'), items = [];
    [['Overview', 'overview']].concat(RES.map(([k, l]) => ['Resources · ' + l, 'resources/' + k]), [['Topology · Chain', 'topology/chain'], ['Topology · Compare clusters', 'topology/compare']],
      AWS.map(([k, l]) => ['AWS · ' + l, 'aws/' + k]), [['Clusters · Sources', 'clusters/sources']]).forEach(([l, p]) => items.push({ k: 'Page', nm: l, run: () => go(p) }));
    items.push({ k: 'Action', nm: 'Add cluster', run: openAdd }, { k: 'Action', nm: 'Open terminal', run: () => termToggle(true) });
    GF.clusters.forEach((x) => items.push({ k: 'Context', nm: `${x.name} · ${x.provider} ${x.region}`, run: () => switchCluster(x.id) }));
    c.issues.forEach((i) => items.push({ k: 'Issue', nm: i.title, sev: i.sev, run: () => go('topology/chain', { issue: i.id }) }));
    G.nodes.forEach((n) => items.push({ k: GF.kindL(n.kind), kind: n.kind, nm: n.t + (n.ns ? '  · ns/' + n.ns : ''), sev: n.sev, run: () => go('topology/chain', { focus: n.id }) }));
    return items;
  }
  function openSearch() { SR.items = searchIndex(); SR.i = 0; el('searchOv').classList.add('open'); el('sq').value = ''; drawSearch(); setTimeout(() => el('sq').focus(), 0); }
  const closeSearch = () => el('searchOv').classList.remove('open');
  function drawSearch() {
    const q = el('sq').value.trim().toLowerCase();
    const terms = q.split(/\s+/), rank = (x) => (x.nm.toLowerCase().indexOf(terms[0]) === 0 ? 0 : 1);
    SR.hits = (q ? SR.items.filter((x) => terms.every((w) => (x.k + ' ' + x.nm).toLowerCase().indexOf(w) >= 0)).sort((a, b) => rank(a) - rank(b)) : SR.items.filter((x) => x.k === 'Issue' || x.k === 'Action')).slice(0, 40);
    SR.i = Math.min(SR.i, Math.max(0, SR.hits.length - 1));
    el('sres').innerHTML = SR.hits.length ? SR.hits.map((x, i) => `<button class="sr${i === SR.i ? ' on' : ''}" data-sr="${i}"><span class="k">${x.kind ? GF.icon(x.kind, 'sm') + ' ' : ''}${esc(x.k)}</span>
      <span class="nm">${x.sev && x.sev !== 'ok' ? `<span class="st ${x.sev}"></span> ` : ''}${esc(x.nm)}</span><span class="go">${/Page|Action|Context/.test(x.k) ? 'Open' : 'Trace'} →</span></button>`).join('')
      : '<div class="iss-none">No match. Try a pod, service, ALB, or certificate name.</div>';
    const on = el('sres').querySelector('.sr.on');
    if (on) on.scrollIntoView({ block: 'nearest' });
  }
  el('sq').addEventListener('input', () => { SR.i = 0; drawSearch(); });
  el('sq').addEventListener('keydown', (e) => {
    if (e.key === 'ArrowDown' || e.key === 'ArrowUp') { e.preventDefault(); SR.i = GF.clamp(SR.i + (e.key === 'ArrowDown' ? 1 : -1), 0, Math.max(0, SR.hits.length - 1)); drawSearch(); }
    else if (e.key === 'Enter') { const x = SR.hits[SR.i]; closeSearch(); if (x) x.run(); }
    else if (e.key === 'Escape') closeSearch();
  });

  /* ---------- terminal ---------- */
  const TM = { tabs: [], cur: 0, seq: 0 };
  const prompt = (t) => `aviral@goldfish ${t.ctx} ~ %`;
  const say = (t, s) => t.out.push(s);
  const echo = (t, v) => say(t, `<span class="p">${esc(prompt(t))}</span> ${esc(v)}`);
  function termToggle(on) {
    S.term = on == null ? !S.term : on;
    el('drawer').classList.toggle('open', S.term);
    el('termBtn').classList.toggle('on', S.term);
    if (S.term && !TM.tabs.length) termNew();
    if (S.term) { drawTerm(); el('tin').focus(); }
    GF.Topo.resize();
  }
  function termNew() {
    if (TM.tabs.length >= 8) { toast('Terminal limit · 8 tabs'); return; }
    const c = cur();
    TM.seq++;
    TM.tabs.push({ id: TM.seq, ctx: c.name, out: [`<span class="d">Goldfish terminal · zsh · context ${esc(c.name)} · Tab completes · sudo asks macOS · type help</span>`], hist: [], hi: 0, confirm: null });
    TM.cur = TM.tabs.length - 1;
    drawTerm();
  }
  function termClose(i) {
    TM.tabs.splice(i, 1);
    if (!TM.tabs.length) { termToggle(false); return; }
    TM.cur = Math.min(TM.cur, TM.tabs.length - 1);
    drawTerm();
  }
  function drawTerm() {
    const t = TM.tabs[TM.cur];
    if (!t) return;
    el('ttabs').innerHTML = TM.tabs.map((x, i) => `<button class="ttab${i === TM.cur ? ' on' : ''}" data-tt="${i}">zsh ${x.id} · ${esc(x.ctx)}<span class="x" data-tx="${i}" title="Close tab">✕</span></button>`).join('') +
      `<button class="tadd" data-tnew="1" title="New tab">+</button><span class="spacer"></span><span class="tmeta">${TM.tabs.length}/8 TABS · DRAG TOP EDGE TO RESIZE</span><button class="tadd" data-tclose="1" title="Hide terminal">▾</button>`;
    el('tout').innerHTML = t.out.join('\n');
    el('tprompt').textContent = prompt(t);
    el('tbody').scrollTop = el('tbody').scrollHeight;
  }
  const MUT = /^kubectl\s.*\b(delete|apply|create|patch|edit|replace|scale|drain|cordon|uncordon|label|annotate|taint|set)\b|^kubectl\s.*\brollout\s+(restart|undo)\b|^aws\s.*\s(delete|create|modify|put|update|terminate|deregister|register)-/;
  function termRun(raw) {
    const t = TM.tabs[TM.cur], cmd = raw.trim();
    echo(t, raw);
    if (t.confirm) {
      const c0 = t.confirm;
      t.confirm = null;
      if (!cmd) { say(t, `<span class="w">confirmed · the native app would now run: ${esc(c0)}</span>`); return drawTerm(); }
      say(t, '<span class="d">mutation cancelled</span>');
    }
    if (!cmd) return drawTerm();
    t.hist.push(cmd); t.hi = t.hist.length;
    if (cmd === 'clear') { t.out = []; return drawTerm(); }
    if (/^sudo\s+/.test(cmd)) {
      drawTerm();
      admin(cmd, (ok) => { say(t, ok ? `<span class="p">[sudo]</span> authorized through the macOS administrator prompt\n<span class="d">(prototype) "${esc(cmd.slice(5))}" would run with elevated rights</span>` : '<span class="e">sudo: authorization cancelled</span>'); drawTerm(); });
      return;
    }
    if (MUT.test(cmd)) { t.confirm = cmd; say(t, `<span class="w">⚠ this changes ${esc(t.ctx)}. Goldfish classifies it as a mutation. Press ⏎ on an empty line to confirm; any other input cancels.</span>`); return drawTerm(); }
    say(t, run(cmd, t));
    drawTerm();
  }
  const pad = (s, n) => String(s).padEnd(n);
  const tint = (sev, s) => (sev === 'crit' ? `<span class="e">${esc(s)}</span>` : sev === 'warn' ? `<span class="w">${esc(s)}</span>` : esc(s));
  function run(cmd, t) {
    const c = GF.clusters.find((x) => x.name === t.ctx) || cur(), tk = cmd.split(/\s+/), bin = tk[0];
    if (bin === 'help') return 'kubectl get pods -n payments · kubectl get pods -A · kubectl top nodes · kubectl -n payments logs <pod> --previous\nkubectl -n payments port-forward svc/payments-api 8080:80 · aws elbv2 describe-target-health · sudo <cmd> · clear';
    if (bin === 'pwd') return '/Users/aviral';
    if (bin === 'whoami') return 'aviral';
    if (bin === 'ls') return 'Desktop    Documents    Downloads    Onfinance';
    if (bin === 'echo') return esc(tk.slice(1).join(' '));
    if (bin === 'kubectl') return kube(tk, c, GF.flat(c));
    if (bin === 'aws') return awsRun(cmd, c);
    return `<span class="e">zsh: command not found: ${esc(bin)}</span>`;
  }
  function kube(tk, c, F) {
    let ns = null;
    const a = [];
    for (let i = 1; i < tk.length; i++) {
      if (tk[i] === '-n' || tk[i] === '--namespace') ns = tk[++i]; else if (tk[i] === '-A' || tk[i] === '--all-namespaces') ns = '*'; else a.push(tk[i]);
    }
    const [verb, what, name] = a, nsq = ns || 'default', inq = (x) => ns === '*' || x.ns === nsq;
    if (verb === 'config' && what === 'current-context') return esc(c.context);
    if (verb === 'get' && /^(po|pod|pods)$/.test(what)) {
      const rows = F.pods.filter(inq), A = ns === '*';
      if (!rows.length) return `No resources found in ${esc(nsq)} namespace.`;
      return [(A ? pad('NAMESPACE', 12) : '') + pad('NAME', 42) + pad('READY', 7) + pad('STATUS', 19) + pad('RESTARTS', 10) + 'AGE']
        .concat(rows.map((p) => esc((A ? pad(p.ns, 12) : '') + pad(p.n, 42) + pad(p.sev === 'ok' ? '1/1' : '0/1', 7)) + tint(p.sev, pad(p.st, 19)) + esc(pad(p.rs, 10) + p.age))).join('\n');
    }
    if ((verb === 'get' || verb === 'top') && /^(no|node|nodes)$/.test(what)) {
      const rows = F.nodes.filter((n) => !name || n.n === name);
      if (verb === 'top') return [pad('NAME', 22) + pad('CPU%', 8) + 'MEMORY%'].concat(rows.map((n) => esc(pad(n.n, 22)) + tint(GF.pct(n.cpu), pad(n.cpu + '%', 8)) + tint(GF.pct(n.mem), n.mem + '%'))).join('\n');
      return [pad('NAME', 22) + pad('STATUS', 9) + pad('ZONE', 13) + 'VERSION'].concat(rows.map((n) => esc(pad(n.n, 22) + pad('Ready', 9) + pad(n.az, 13) + 'v' + c.version + '.4'))).join('\n');
    }
    if (verb === 'get' && /^(ns|namespace|namespaces)$/.test(what)) return [pad('NAME', 16) + pad('STATUS', 9) + 'AGE'].concat(F.nss.map((n) => esc(pad(n.n, 16) + pad('Active', 9) + n.age))).join('\n');
    if (verb === 'get' && /^(svc|service|services)$/.test(what)) {
      const rows = F.svcs.filter(inq);
      return rows.length ? [pad('NAME', 36) + pad('TYPE', 11) + pad('CLUSTER-IP', 17) + 'PORT(S)'].concat(rows.map((s) => esc(pad(s.n, 36) + pad(s.type, 11) + pad(s.ip, 17) + s.port + '/TCP'))).join('\n') : `No resources found in ${esc(nsq)} namespace.`;
    }
    if (verb === 'logs') {
      const pod = a.slice(1).find((x) => x[0] !== '-') || '';
      if (/qq4c/.test(pod)) return 'level=info msg="payments-api 2.14.1 listening" port=8080\nlevel=info msg="warming ledger cache" entries=1840000\n<span class="w">level=warn msg="heap above soft limit" heap_mib=702 limit_mib=768</span>\n<span class="e">fatal error: runtime: out of memory</span>\n<span class="d">previous container terminated · reason OOMKilled · exit code 137</span>';
      return F.pods.some((p) => p.n === pod) ? 'level=info msg="request served" route=/healthz status=200 ms=2\nlevel=info msg="request served" route=/pay/charge status=200 ms=41' : `<span class="e">Error from server (NotFound): pods "${esc(pod)}" not found</span>`;
    }
    if (verb === 'describe') {
      const id = what && what.indexOf('/') > 0 ? what.split('/')[1] : name, n = GF.buildChain(c, 'all').nodes.find((x) => x.t === id);
      return n ? [`Name:      ${n.t}`, `Kind:      ${n.kind}`].concat(n.ns ? [`Namespace: ${n.ns}`] : [], n.facts.map(([k, v]) => pad(k + ':', 11) + v)).map(esc).join('\n') : `<span class="e">Error from server (NotFound): ${esc(what || '')} "${esc(id || '')}" not found</span>`;
    }
    if (verb === 'port-forward') {
      const [lp, rp] = String(name || '8080').split(':');
      return `Forwarding from 127.0.0.1:${esc(lp)} -> ${esc(rp || lp)}\nForwarding from [::1]:${esc(lp)} -> ${esc(rp || lp)}\n<span class="d">(prototype) the native app keeps this forward alive in this tab until ⌃C</span>`;
    }
    if (verb === 'rollout' && what === 'status') return /payments-api/.test(name || '') && c.id === 'prod-use1' ? '<span class="w">Waiting for deployment "payments-api" rollout to finish: 2 of 3 updated replicas are available...</span>' : `${esc(name || what)} successfully rolled out`;
    return `<span class="d">(prototype) kubectl output for "${esc(a.join(' '))}" appears here. The native app runs kubectl with your kubeconfig.</span>`;
  }
  function awsRun(cmd, c) {
    if (/describe-target-health/.test(cmd)) {
      const tgs = c.ing.reduce((a, i) => a.concat(i.paths.map((p) => p.tg).filter(Boolean)), []), tg = tgs.find((t) => cmd.indexOf(t.n) >= 0) || tgs[0];
      if (!tg) return '<span class="e">An error occurred (TargetGroupNotFound)</span>';
      const rows = Array.from({ length: tg.tot }, (_, i) => i < tg.ok ? `  { "Target": { "Id": "10.40.${12 + i * 4}.${17 + i * 9}", "Port": ${tg.port} }, "TargetHealth": { "State": "healthy" } }`
        : `<span class="e">  { "Target": { "Id": "10.40.17.52", "Port": ${tg.port} }, "TargetHealth": { "State": "unhealthy", "Reason": "Target.FailedHealthChecks" } }</span>`);
      return `<span class="d"># ${esc(tg.n)}</span>\n{ "TargetHealthDescriptions": [\n${rows.join(',\n')}\n] }`;
    }
    if (/eks list-clusters/.test(cmd)) return `{ "clusters": [ ${GF.clusters.filter((x) => x.provider === 'EKS').map((x) => '"' + esc(x.name) + '"').join(', ')} ] }`;
    if (/sts get-caller-identity/.test(cmd)) return '{ "Account": "482100009017", "Arn": "arn:aws:sts::482100009017:assumed-role/platform-readonly/aviral" }';
    return '<span class="d">(prototype) aws CLI output appears here. Goldfish uses your AWS profile and stores no credentials.</span>';
  }
  function words() {
    const F = GF.flat(cur());
    return ['kubectl', 'aws', 'sudo', 'clear', 'help', 'get', 'describe', 'logs', 'top', 'port-forward', 'rollout', 'status', 'config', 'current-context', 'pods', 'nodes', 'namespaces',
      'services', 'ingress', 'deployments', 'events', 'hpa', 'endpointslices', '--previous', '--tail=200', '-n', '-A', 'elbv2', 'describe-target-health', 'describe-load-balancers',
      'eks', 'list-clusters', 'acm', 'describe-certificate', 'sts', 'get-caller-identity'].concat(F.nss.map((n) => n.n), F.pods.map((p) => p.n), F.svcs.map((s) => 'svc/' + s.n), F.nodes.map((n) => n.n));
  }
  function complete(inp, t) {
    const pos = inp.selectionStart, pre = inp.value.slice(0, pos), w = (pre.match(/(\S*)$/) || ['', ''])[1];
    const cands = Array.from(new Set(words())).filter((x) => x.indexOf(w) === 0 && x !== w);
    if (!cands.length) return;
    let rep = cands[0] + ' ';
    if (cands.length > 1) {
      let p = cands[0];
      cands.forEach((x) => { while (x.indexOf(p) !== 0) p = p.slice(0, -1); });
      if (p.length <= w.length) { echo(t, inp.value); say(t, `<span class="d">${cands.slice(0, 30).map(esc).join('   ')}</span>`); drawTerm(); return; }
      rep = p;
    }
    inp.value = pre.slice(0, pre.length - w.length) + rep + inp.value.slice(pos);
    const np = pre.length - w.length + rep.length;
    inp.setSelectionRange(np, np);
  }
  function admin(cmd, cb) {
    el('adminCmd').textContent = cmd; el('adminPw').value = '';
    el('adminOv').classList.add('open');
    setTimeout(() => el('adminPw').focus(), 0);
    const done = (ok) => { el('adminOv').classList.remove('open'); el('adminOk').onclick = el('adminNo').onclick = el('adminPw').onkeydown = null; cb(ok); el('tin').focus(); };
    el('adminOk').onclick = () => done(true);
    el('adminNo').onclick = () => done(false);
    el('adminPw').onkeydown = (e) => { if (e.key === 'Enter') done(true); else if (e.key === 'Escape') done(false); };
  }
  function termExec(cmd) { termToggle(true); termRun(cmd); }
  el('tin').addEventListener('keydown', (e) => {
    const t = TM.tabs[TM.cur], inp = e.target;
    if (!t) return;
    if (e.key === 'Enter') { const v = inp.value; inp.value = ''; termRun(v); }
    else if (e.key === 'Tab') { e.preventDefault(); complete(inp, t); }
    else if (e.key === 'ArrowUp') { e.preventDefault(); if (t.hi > 0) inp.value = t.hist[--t.hi]; }
    else if (e.key === 'ArrowDown') { e.preventDefault(); if (t.hi < t.hist.length) { t.hi++; inp.value = t.hist[t.hi] || ''; } }
    else if (e.ctrlKey && e.key === 'l') { e.preventDefault(); t.out = []; drawTerm(); }
    else if (e.ctrlKey && e.key === 'c') { e.preventDefault(); echo(t, inp.value + '^C'); t.confirm = null; inp.value = ''; drawTerm(); }
  });
  el('tbody').addEventListener('mouseup', () => { if (!String(window.getSelection())) el('tin').focus(); });
  el('grip').addEventListener('pointerdown', (e) => {
    const g = e.currentTarget;
    g.setPointerCapture(e.pointerId);
    const mv = (ev) => { const r = el('main').getBoundingClientRect(); document.documentElement.style.setProperty('--drawer-h', GF.clamp(r.bottom - ev.clientY, 140, r.height * 0.75) + 'px'); GF.Topo.resize(); };
    const up = () => { g.removeEventListener('pointermove', mv); g.removeEventListener('pointerup', up); };
    g.addEventListener('pointermove', mv); g.addEventListener('pointerup', up);
  });

  /* ---------- global wiring ---------- */
  document.addEventListener('click', (e) => {
    const t = e.target, menu = el('ctxMenu');
    if (!menu.hidden && !t.closest('#ctxMenu') && !t.closest('#ctxBtn')) menu.hidden = true;
    if (t === el('searchOv')) return closeSearch();
    if (t === el('addOv')) return closeAdd();
    const b = t.closest('[data-copy],[data-run],[data-add],[data-cluster],[data-cmp],[data-nav],[data-trace],[data-go-issue],[data-sr],[data-tx],[data-tt],[data-tnew],[data-tclose],[data-railmin]');
    if (!b) return;
    const d = b.dataset;
    if (d.copy != null) return copy(d.copy);
    if (d.run != null) return termExec(d.run);
    if (d.add) return openAdd();
    if (d.cluster) return switchCluster(d.cluster);
    if (d.cmp) { switchCluster(d.cmp, true); return go('topology/chain', { stage: d.stage }); }
    if (d.nav) { menu.hidden = true; return go(d.nav); }
    if (d.trace) return go('topology/chain', { focus: d.trace });
    if (d.goIssue) return go('topology/chain', { issue: d.goIssue });
    if (d.sr) { const x = SR.hits[+d.sr]; closeSearch(); return x && x.run(); }
    if (d.tx) return termClose(+d.tx);
    if (d.tt) { TM.cur = +d.tt; drawTerm(); return el('tin').focus(); }
    if (d.tnew) { termNew(); return el('tin').focus(); }
    if (d.tclose) return termToggle(false);
    if (d.railmin) { el('app').classList.toggle('rail-min'); rail(); GF.Topo.resize(); }
  });
  el('ctxBtn').addEventListener('click', () => { if (el('ctxMenu').hidden) openMenu(); else el('ctxMenu').hidden = true; });
  el('searchBtn').addEventListener('click', openSearch);
  el('termBtn').addEventListener('click', () => termToggle());
  el('nsSel').addEventListener('change', (e) => { S.ns = e.target.value; here(); });
  document.addEventListener('keydown', (e) => {
    const k = e.key, typing = /INPUT|SELECT|TEXTAREA/.test((document.activeElement || {}).tagName || '');
    if ((e.metaKey || e.ctrlKey) && k.toLowerCase() === 'k') { e.preventDefault(); return el('searchOv').classList.contains('open') ? closeSearch() : openSearch(); }
    if ((e.ctrlKey && k === '`') || (e.metaKey && k.toLowerCase() === 'j')) { e.preventDefault(); return termToggle(); }
    if (e.metaKey && /^[1-9]$/.test(k) && GF.clusters[+k - 1]) { e.preventDefault(); return switchCluster(GF.clusters[+k - 1].id); }
    if (el('searchOv').classList.contains('open') || el('adminOv').classList.contains('open')) return;
    if (k === 'Escape' && el('addOv').classList.contains('open')) return closeAdd();
    if (k === 'Escape' && !el('ctxMenu').hidden) { el('ctxMenu').hidden = true; return; }
    if (typing) return;
    if (S.route === 'topology' && S.sub === 'chain' && GF.Topo.onKey(e)) e.preventDefault();
  });
  window.addEventListener('resize', () => GF.Topo.resize());
  window.addEventListener('hashchange', render);
  let age = 2;
  const tick = () => {
    el('clock').textContent = 'UTC ' + new Date().toISOString().slice(11, 19);
    age = (age + 1) % 15;
    el('sync').innerHTML = `<i></i>LIVE · synced ${age}s ago`;
  };
  tick(); setInterval(tick, 1000);
  if (!location.hash) location.hash = '#/overview'; else render();
})();
