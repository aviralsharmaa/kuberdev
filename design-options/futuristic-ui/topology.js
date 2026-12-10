/* Goldfish topology: chain builder and freepad (pan, zoom, drag, minimap). Design prototype only. */
(function () {
  'use strict';
  const GF = window.GF;
  const W = 192, H = 58, COL = 236, ROW = 74, SW = 64;
  const RANK = { ok: 0, unk: 1, warn: 2, crit: 3 };
  const worst = (...a) => a.reduce((m, s) => (RANK[s] > RANK[m] ? s : m), 'ok');
  const pct = (v) => (v >= 90 ? 'crit' : v >= 75 ? 'warn' : 'ok');
  const esc = (s) => String(s == null ? '' : s).replace(/[&<>"']/g, (ch) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[ch]));
  const pad2 = (n) => String(n).padStart(2, '0');
  const clamp = (v, a, b) => Math.max(a, Math.min(b, v));
  const SEV = { ok: 'Nominal', warn: 'Degraded', crit: 'Failing', unk: 'Unresolved' };
  const KIND = { TargetGroup: 'Target group', ListenerRule: 'Listener rule', Route53: 'Route 53', ACM: 'ACM cert' };
  const kindL = (k) => KIND[k] || k;
  const STAGES = [
    { k: 'ns', l: 'Namespace', ic: 'Namespace' }, { k: 'wl', l: 'Workload', ic: 'Deployment' }, { k: 'pod', l: 'Pods', ic: 'Pod' }, { k: 'svc', l: 'Service', ic: 'Service' },
    { k: 'eps', l: 'Endpoints', ic: 'EndpointSlice' }, { k: 'ing', l: 'Ingress', ic: 'Ingress' }, { k: 'tg', l: 'Target group', ic: 'TargetGroup' }, { k: 'rule', l: 'Listener rule', ic: 'ListenerRule' },
    { k: 'alb', l: 'Load balancer', ic: 'ALB' }, { k: 'dns', l: 'Route 53', ic: 'Route53' }, { k: 'node', l: 'Node', ic: 'Node' }, { k: 'net', l: 'Subnet · VPC', ic: 'Subnet' },
  ];
  Object.assign(GF, { worst, pct, esc, pad2, clamp, SEV, kindL, STAGES });

  const podSev = (p) => p.sev || (p.st === 'Running' || p.st === 'Completed' ? 'ok' : p.st === 'Pending' ? 'warn' : 'crit');
  const hpaSev = (h) => (h.cur >= h.max && h.v > h.t ? 'warn' : 'ok');
  const suffix = (s) => { let h = 7; for (const ch of s) h = (h * 31 + ch.charCodeAt(0)) >>> 0; return h.toString(36).slice(-5); };
  const put = (o, x) => Object.assign({}, o, x);

  GF.flat = function (c) {
    if (c._flat) return c._flat;
    const F = { pods: [], wls: [], svcs: [], cms: [], secs: [], pvcs: [], hpas: [], vpas: [], nss: [], ings: [] };
    F.nodes = c.nodes.map((n) => put(n, { id: 'node:' + n.n, sev: worst(pct(n.cpu), pct(n.mem)) }));
    c.ns.forEach((ns) => {
      const row = { n: ns.n, age: ns.age, wl: ns.wl.length, pods: 0, bad: 0, id: 'ns:' + ns.n, sev: 'ok' };
      ns.wl.forEach((w) => {
        const id = 'wl:' + ns.n + '/' + w.n, ready = w.pods.filter((p) => podSev(p) === 'ok').length;
        F.wls.push(put(w, { ns: ns.n, id, ready, sev: ready === w.rep ? 'ok' : ready === 0 ? 'crit' : 'warn' }));
        w.pods.forEach((p) => {
          const s = podSev(p); row.pods++; if (s !== 'ok') row.bad++; row.sev = worst(row.sev, s);
          F.pods.push(put(p, { ns: ns.n, wl: w.n, wk: w.k, id: 'pod:' + ns.n + '/' + p.n, sev: s, lim: w.lim }));
        });
        if (w.svc) F.svcs.push(put(w.svc, { ns: ns.n, wl: w.n, id: 'svc:' + ns.n + '/' + w.svc.n, ready, tot: w.pods.length, sev: ready === w.pods.length ? 'ok' : ready === 0 ? 'crit' : 'warn' }));
        (w.cm || []).forEach((x) => F.cms.push(put(x, { ns: ns.n, used: w.n, id: 'cm:' + ns.n + '/' + x.n })));
        (w.sec || []).forEach((x) => F.secs.push(put(x, { ns: ns.n, used: w.n, id: 'secret:' + ns.n + '/' + x.n })));
        (w.pvc || []).forEach((x) => F.pvcs.push(put(x, { ns: ns.n, used: w.pods[0] ? w.pods[0].n : '—', id: 'pvc:' + ns.n + '/' + x.n, sev: x.st === 'Bound' ? 'ok' : 'warn' })));
        if (w.hpa) F.hpas.push(put(w.hpa, { n: w.n, ns: ns.n, target: w.k + '/' + w.n, id: 'hpa:' + ns.n + '/' + w.n, sev: hpaSev(w.hpa) }));
        if (w.vpa) F.vpas.push(put(w.vpa, { n: w.n, ns: ns.n, target: w.k + '/' + w.n, id, lim: w.lim }));
      });
      row.alerts = c.issues.filter((i) => i.ns === ns.n).length;
      F.nss.push(row);
    });
    c.ing.forEach((i) => {
      const missing = i.paths.filter((p) => !F.svcs.some((s) => s.ns === i.ns && s.n === p.svc));
      F.ings.push(put(i, { id: 'ing:' + i.ns + '/' + i.n, missing, sev: missing.length ? 'warn' : 'ok' }));
    });
    return (c._flat = F);
  };

  GF.buildChain = function (c, scope) {
    const F = GF.flat(c);
    const G = { nodes: [], byId: {}, edges: [], seen: {} };
    const add = (o) => { if (G.byId[o.id]) return G.byId[o.id]; o.lane = o.lane || 'main'; G.byId[o.id] = o; G.nodes.push(o); return o; };
    const link = (a, b, ev, mode) => {
      if (!a || !b || G.seen[a.id + '>' + b.id]) return;
      G.seen[a.id + '>' + b.id] = 1; G.edges.push({ a: a.id, b: b.id, ev, mode: mode || 'worst' });
    };
    const inScope = (n) => scope === 'all' || scope === n;
    const nodeOf = (name) => {
      const nd = F.nodes.find((x) => x.n === name);
      if (!nd) return null;
      const nn = add({ id: nd.id, kind: 'Node', sk: 'node', lane: 'infra', col: 2, t: nd.n, s: `cpu ${nd.cpu}% · mem ${nd.mem}%`, tag: nd.az, sev: nd.sev,
        facts: [['Instance', nd.type], ['Zone', nd.az], ['CPU', nd.cpu + '%'], ['Memory', nd.mem + '%'], ['Pods', nd.pods + ' / ' + nd.cap], ['Condition', nd.cond || 'Ready'], ['Age', nd.age]],
        cmds: [`kubectl top node ${nd.n}`, `kubectl describe node ${nd.n}`] });
      const sb = c.subnets.find((s) => s.id === nd.subnet);
      if (sb && c.vpc) {
        const sn = add({ id: 'subnet:' + sb.id, kind: 'Subnet', sk: 'net', lane: 'infra', col: 3, t: sb.id, s: `${sb.cidr} · ${sb.free} free IPs`, tag: sb.az, sev: sb.free < 32 ? 'warn' : 'ok',
          facts: [['CIDR', sb.cidr], ['Zone', sb.az], ['Free IPs', sb.free + ' / ' + sb.total], ['VPC', c.vpc.id]], cmds: [`aws ec2 describe-subnets --subnet-ids ${sb.id}`] });
        link(nn, sn, `node ENI attached in ${sb.id} (${sb.az})`, 'to');
        link(sn, add({ id: 'vpc:' + c.vpc.id, kind: 'VPC', sk: 'net', lane: 'infra', col: 4, t: c.vpc.id, s: c.vpc.cidr, tag: c.region, sev: 'ok',
          facts: [['CIDR', c.vpc.cidr], ['Subnets', c.subnets.length], ['Region', c.region]], cmds: [`aws ec2 describe-vpcs --vpc-ids ${c.vpc.id}`] }), `${sb.id} belongs to ${c.vpc.id}`, 'to');
      }
      return nn;
    };
    c.ns.filter((ns) => inScope(ns.n)).forEach((ns) => {
      const fn = F.nss.find((x) => x.n === ns.n);
      const nsN = add({ id: fn.id, kind: 'Namespace', sk: 'ns', col: 0, scope: true, ns: ns.n, tag: c.name, t: ns.n, sev: fn.sev,
        s: `${fn.wl} workloads · ${fn.pods} pods${fn.bad ? ' · ' + fn.bad + ' down' : ''}`,
        facts: [['Cluster', c.name], ['Workloads', fn.wl], ['Pods', fn.pods + (fn.bad ? ` (${fn.bad} not ready)` : '')], ['Age', fn.age]],
        cmds: [`kubectl get all -n ${ns.n}`, `kubectl get events -n ${ns.n} --sort-by=.lastTimestamp`] });
      ns.wl.forEach((w) => {
        const fw = F.wls.find((x) => x.id === 'wl:' + ns.n + '/' + w.n), kl = w.k.toLowerCase();
        const wN = add({ id: fw.id, kind: w.k, sk: 'wl', col: 1, ns: ns.n, t: w.n, s: `${fw.ready}/${w.rep} ready · ${w.img.split(':').pop()}`, sev: fw.sev,
          facts: [['Image', w.img], ['Replicas', `${fw.ready}/${w.rep} ready`], ['Strategy', w.strat], ['Limits', `cpu ${w.lim.cpu} · mem ${w.lim.mem}`], ['Age', w.age]],
          cmds: [`kubectl -n ${ns.n} rollout status ${kl}/${w.n}`, `kubectl -n ${ns.n} get ${kl} ${w.n} -o yaml`] });
        link(nsN, wN, `namespace ${ns.n} contains ${kl}/${w.n}`, 'to');
        const pods = F.pods.filter((p) => p.ns === ns.n && p.wl === w.n).map((p) => {
          const rs = p.n.split('-').slice(0, -1).join('-');
          const pN = add({ id: p.id, kind: 'Pod', sk: 'pod', col: 2, ns: ns.n, grp: fw.id, t: p.n, sev: p.sev,
            s: p.sev === 'ok' ? `${p.st} · ${p.cpu}m · ${p.mem}Mi` : p.st + (p.why ? ' · ' + p.why : ''),
            facts: [['Phase', p.st + (p.why ? ` (last: ${p.why})` : '')], ['Restarts', p.rs], ['CPU', p.cpu + 'm'], ['Memory', `${p.mem}Mi / ${w.lim.mem}`], ['Node', p.node],
              ['Owner', w.k === 'StatefulSet' ? 'StatefulSet/' + w.n : 'ReplicaSet/' + rs], ['Age', p.age]],
            cmds: [`kubectl -n ${ns.n} logs ${p.n}${p.rs ? ' --previous' : ''} --tail=200`, `kubectl -n ${ns.n} describe pod ${p.n}`] });
          link(wN, pN, w.k === 'StatefulSet' ? `ownerReference StatefulSet/${w.n}` : `ownerReference ReplicaSet/${rs} → Deployment/${w.n}`, 'to');
          link(pN, nodeOf(p.node), `spec.nodeName = ${p.node}`, 'to');
          return pN;
        });
        if (w.hpa) {
          const h = F.hpas.find((x) => x.id === 'hpa:' + ns.n + '/' + w.n);
          link(add({ id: h.id, kind: 'HPA', lane: 'cfg', col: 1, ns: ns.n, t: w.n, s: `${h.cur}/${h.max} replicas · ${h.m} ${h.v}%`, sev: h.sev,
            facts: [['Target', h.target], ['Replicas', `${h.cur} (min ${h.min}, max ${h.max})`], ['Metric', `${h.m} ${h.v}% / target ${h.t}%`], ['State', h.sev === 'ok' ? 'Scaling normally' : 'Pinned at max replicas']],
            cmds: [`kubectl -n ${ns.n} describe hpa ${w.n}`] }), wN, `scaleTargetRef ${w.k}/${w.n}`, 'from');
        }
        (w.cm || []).forEach((x) => link(wN, add({ id: 'cm:' + ns.n + '/' + x.n, kind: 'ConfigMap', lane: 'cfg', col: 2, ns: ns.n, t: x.n, s: `${x.keys} keys`, sev: 'ok',
          facts: [['Keys', x.keys], ['Used by', w.n]], cmds: [`kubectl -n ${ns.n} get configmap ${x.n} -o yaml`] }), `pod template envFrom configMapRef/${x.n}`, 'to'));
        (w.sec || []).forEach((x) => link(wN, add({ id: 'secret:' + ns.n + '/' + x.n, kind: 'Secret', lane: 'cfg', col: 2, ns: ns.n, t: x.n, s: `${x.type} · ${x.keys} keys · values not read`, sev: 'ok',
          facts: [['Type', x.type], ['Keys', x.keys + ' (names only)'], ['Values', 'never read or shown'], ['Used by', w.n]],
          cmds: [`kubectl -n ${ns.n} get secret ${x.n} -o jsonpath='{.metadata}'`] }), `pod template secretKeyRef/${x.n} · metadata only`, 'to'));
        (w.pvc || []).forEach((x) => link(pods[0], add({ id: 'pvc:' + ns.n + '/' + x.n, kind: 'PVC', lane: 'cfg', col: 3, ns: ns.n, t: x.n, s: `${x.size} · ${x.cls} · ${x.st}`, sev: x.st === 'Bound' ? 'ok' : 'warn',
          facts: [['Capacity', x.size], ['Class', x.cls], ['Status', x.st], ['Volume', x.vol]], cmds: [`kubectl -n ${ns.n} describe pvc ${x.n}`] }), `volumes[].persistentVolumeClaim ${x.n}`, 'to'));
        if (!w.svc) return;
        const s = F.svcs.find((x) => x.id === 'svc:' + ns.n + '/' + w.svc.n), lp = s.port < 1024 ? 8000 + s.port : s.port;
        const sN = add({ id: s.id, kind: 'Service', sk: 'svc', col: 3, ns: ns.n, t: s.n, s: `${s.type} · ${s.port}→${s.tp}`, sev: s.sev,
          facts: [['Type', s.type], ['Cluster IP', s.ip], ['Ports', `${s.port} → ${s.tp}/TCP`], ['Selector', 'app=' + w.n], ['Endpoints', `${s.ready}/${s.tot} ready`]],
          cmds: [`kubectl -n ${ns.n} port-forward svc/${s.n} ${lp}:${s.port}`, `kubectl -n ${ns.n} describe svc ${s.n}`] });
        pods.forEach((p) => link(p, sN, `selector app=${w.n} matches ${p.t}${p.sev === 'ok' ? '' : ' · endpoint NotReady'}`, 'from'));
        link(sN, add({ id: 'eps:' + ns.n + '/' + s.n, kind: 'EndpointSlice', sk: 'eps', col: 4, ns: ns.n, t: s.n + '-' + suffix(s.n), s: `${s.ready}/${s.tot} ready · :${s.tp}`, sev: s.sev,
          facts: [['Service', s.n], ['Ready', `${s.ready}/${s.tot}`], ['Port', s.tp + '/TCP'], ['Address type', 'IPv4']],
          cmds: [`kubectl -n ${ns.n} get endpointslices -l kubernetes.io/service-name=${s.n} -o wide`] }), `label kubernetes.io/service-name=${s.n}`, 'worst');
      });
    });
    const albOf = (name) => {
      const a = c.albs.find((x) => x.n === name);
      if (!a) return null;
      const aN = add({ id: 'alb:' + a.n, kind: 'ALB', sk: 'alb', col: 8, aws: true, t: a.n, s: `${a.scheme} · AZ ${a.azs}`, sev: 'ok',
        facts: [['Scheme', a.scheme], ['DNS', a.dns], ['Listeners', a.listeners], ['Certificate', a.cert], ['WAF', a.waf], ['Security group', a.sg], ['Ingress group', a.group]],
        cmds: [`aws elbv2 describe-load-balancers --names ${a.n}`, `aws elbv2 describe-listeners --load-balancer-arn <arn of ${a.n}>`] });
      c.certs.filter((x) => x.used === a.n).forEach((x) => link(add({ id: 'cert:' + x.d, kind: 'ACM', lane: 'cfg', col: 7, aws: true, t: x.d, sev: x.days < 7 ? 'crit' : x.days < 30 ? 'warn' : 'ok',
        s: `expires in ${x.days}d · ${x.renewal.toLowerCase().replace('_', ' ')}`,
        facts: [['Status', x.status], ['Expires in', x.days + ' days'], ['Renewal', x.renewal], ['ARN', x.arn]], cmds: [`aws acm describe-certificate --certificate-arn ${x.arn}`] }), aN, `certificate on the HTTPS:443 listener of ${a.n}`, 'from'));
      c.wafs.filter((x) => x.alb === a.n).forEach((x) => link(add({ id: 'waf:' + x.n, kind: 'WAF', lane: 'cfg', col: 8, aws: true, t: x.n, s: `${x.rules} rules · ${x.blocked} blocked/h`, sev: 'ok',
        facts: [['Rules', x.rules], ['Blocked (1h)', x.blocked], ['Associated', a.n]], cmds: [`aws wafv2 get-web-acl-for-resource --resource-arn <arn of ${a.n}>`] }), aN, `WebACL ${x.n} associated with ${a.n}`, 'from'));
      return aN;
    };
    F.ings.filter((i) => inScope(i.ns)).forEach((i) => {
      const iN = add({ id: i.id, kind: 'Ingress', sk: 'ing', col: 5, ns: i.ns, t: i.n, s: `${i.host} · ${i.paths.length} path${i.paths.length > 1 ? 's' : ''}`, sev: i.sev,
        facts: [['Class', 'alb'], ['Host', i.host], ['Paths', i.paths.map((p) => `${p.p} → ${p.svc}:${p.port}`).join(' · ')], ['Load balancer', i.alb]]
          .concat(i.missing.length ? [['Unresolved', i.missing.map((p) => p.svc).join(', ') + ' not found']] : []),
        cmds: [`kubectl -n ${i.ns} describe ingress ${i.n}`] });
      i.paths.forEach((p) => {
        const eps = G.byId['eps:' + i.ns + '/' + p.svc];
        if (eps) link(eps, iN, `backend ${p.svc}:${p.port} serves ${p.p}`, 'from');
        else link(add({ id: 'svc:' + i.ns + '/' + p.svc, kind: 'Service', sk: 'svc', col: 3, ns: i.ns, unk: true, t: p.svc, s: 'not found · no endpoints', sev: 'unk',
          facts: [['Lookup', `svc/${p.svc} in ${i.ns}`], ['Result', 'NotFound'], ['Referenced by', `ingress ${i.n} ${p.p}`]], cmds: [`kubectl -n ${i.ns} get svc ${p.svc}`] }),
          iN, `backend ${p.svc}:${p.port} for ${p.p}. The service does not exist, so there is no endpoint evidence.`, 'unk');
        if (!p.tg) return;
        const aN = albOf(i.alb), t = p.tg;
        if (!aN) return;
        const tN = add({ id: 'tg:' + t.n, kind: 'TargetGroup', sk: 'tg', col: 6, aws: true, t: t.n, s: `${t.ok}/${t.tot} healthy · ${t.type}:${t.port}`, sev: t.ok === t.tot ? 'ok' : t.ok === 0 ? 'crit' : 'warn',
          facts: [['Target type', t.type], ['Port', t.port], ['Healthy', `${t.ok}/${t.tot}`], ['Binding', 'TargetGroupBinding ' + t.n], ['Health check', 'HTTP /healthz · 15s']],
          cmds: [`aws elbv2 describe-target-health --target-group-arn <arn of ${t.n}>`, `kubectl -n ${i.ns} get targetgroupbinding ${t.n} -o yaml`] });
        link(iN, tN, `TargetGroupBinding ${t.n} registers endpoint IPs (target-type ${t.type})`, 'worst');
        const rN = add({ id: 'rule:' + i.ns + '/' + i.n + p.p, kind: 'ListenerRule', sk: 'rule', col: 7, aws: true, t: `HTTPS:443 ${p.p}`, s: `priority ${p.prio} · ${i.host}`, sev: 'ok',
          facts: [['Listener', 'HTTPS:443'], ['Conditions', `host ${i.host} · path ${p.p}`], ['Action', 'forward → ' + t.n], ['Priority', p.prio]],
          cmds: [`aws elbv2 describe-rules --listener-arn <arn of ${i.alb} HTTPS:443>`] });
        link(tN, rN, `rule priority ${p.prio} forwards to ${t.n}`, 'from');
        link(rN, aN, `rule belongs to the HTTPS:443 listener of ${i.alb}`, 'from');
        c.dns.filter((d) => d.n === i.host && d.alb === i.alb).forEach((d) => link(aN, add({ id: 'dns:' + d.n, kind: 'Route53', sk: 'dns', col: 9, aws: true, t: d.n, s: `${d.type} · ${d.zone}`, sev: 'ok',
          facts: [['Record', d.n], ['Type', d.type], ['Zone', d.zone], ['Target', i.alb]],
          cmds: [`aws route53 list-resource-record-sets --hosted-zone-id <id of ${d.zone}> --query "ResourceRecordSets[?Name=='${d.n}.']"`] }), `${d.n} alias points at the ${i.alb} DNS name`, 'from'));
      });
    });
    G.edges.forEach((e) => {
      const A = G.byId[e.a], B = G.byId[e.b];
      e.st = e.mode === 'unk' ? 'unk' : e.mode === 'to' ? B.sev : e.mode === 'from' ? A.sev : worst(A.sev, B.sev);
    });
    G.issues = c.issues.filter((i) => G.byId[i.root]);
    layout(G);
    return G;
  };

  function layout(G) {
    const main = G.nodes.filter((n) => n.lane === 'main');
    const near = (n, dir) => G.edges.filter((e) => (dir < 0 ? e.b : e.a) === n.id).map((e) => G.byId[dir < 0 ? e.a : e.b])
      .filter((m) => m.lane === 'main' && m.y != null && (dir < 0 ? m.col < n.col : m.col === n.col + 1));
    const mean = (a) => a.reduce((s, m) => s + m.y, 0) / a.length;
    const settle = (l) => { l.sort((a, b) => a.y - b.y); for (let i = 1; i < l.length; i++) if (l[i].y < l[i - 1].y + ROW) l[i].y = l[i - 1].y + ROW; };
    let y = 0, lastNs = null, lastGrp = null;
    main.filter((n) => n.col === 2).forEach((n) => {
      if (lastNs !== null) y += n.ns !== lastNs ? 34 : n.grp !== lastGrp ? 12 : 0;
      n.y = y; y += ROW; lastNs = n.ns; lastGrp = n.grp;
    });
    [1, 0].forEach((col) => {
      const l = main.filter((n) => n.col === col);
      l.forEach((n) => { const k = near(n, 1); n.y = k.length ? mean(k) : null; });
      l.forEach((n) => { if (n.y == null) { n.y = y; y += ROW; } });
      settle(l);
    });
    for (let col = 3; col <= 9; col++) {
      const l = main.filter((n) => n.col === col);
      l.forEach((n) => {
        const p = near(n, -1);
        if (p.length) { n.y = mean(p); return; }
        const same = main.filter((m) => m.ns === n.ns && m.col === 2 && m.y != null);
        n.y = same.length ? same[same.length - 1].y : 0;
      });
      settle(l);
    }
    const ys = main.map((n) => n.y), top = ys.length ? Math.min(...ys) : 0, bot = (ys.length ? Math.max(...ys) : 0) + H;
    const lane = (name, base, dir) => {
      const cols = {};
      G.nodes.filter((n) => n.lane === name).forEach((n) => (cols[n.col] = cols[n.col] || []).push(n));
      Object.values(cols).forEach((l) => l.forEach((n, j) => { n.y = dir < 0 ? base - (l.length - 1 - j) * ROW : base + j * ROW; }));
    };
    lane('cfg', top - 84 - H, -1);
    lane('infra', bot + 84, 1);
    G.nodes.forEach((n) => { n.x = n.x0 = n.col * COL; n.y = n.y0 = Math.round(n.y); });
    G.top = top; G.bot = bot;
  }

  /* ---------- freepad view ---------- */
  const T = (GF.Topo = { layers: { cfg: true, infra: true, aws: true }, mini: true, hudIss: true, views: {}, v: { x: 0, y: 0, k: 1 }, els: {}, small: {} });
  const el = (id) => document.getElementById(id);
  const LS = {
    get(k) { try { return JSON.parse(localStorage.getItem(k) || 'null'); } catch (e) { return null; } },
    set(k, v) { try { localStorage.setItem(k, JSON.stringify(v)); } catch (e) { /* storage unavailable */ } },
    del(k) { try { localStorage.removeItem(k); } catch (e) { /* storage unavailable */ } },
  };
  const posKey = () => 'goldfish.pad.v1:' + T.k;
  const vis = (n) => (n.lane === 'infra' ? T.layers.infra : n.lane === 'cfg' ? (n.aws ? T.layers.aws : T.layers.cfg) : n.aws ? T.layers.aws : true);
  const curIssue = () => (T.issue && T.G.issues.find((i) => i.id === T.issue)) || null;
  const pathSet = () => { const i = curIssue(); return i ? new Set(i.path) : null; };
  const stageOf = (i) => { const n = T.G.byId[i.root]; return n ? (n.lane === 'main' ? STAGES[n.col].l : kindL(n.kind)) : '—'; };
  const inspOpen = () => !!(T.sel || T.edge != null || T.issue);
  GF.cmd = (c) => `<div class="copy"><code title="${esc(c)}">${esc(c)}</code><em><button data-copy="${esc(c)}">Copy</button> · <button data-run="${esc(c)}">Run</button></em></div>`;
  const cmdBlock = (cmds) => (cmds && cmds.length ? `<div class="insp-s"><span class="lbl">Commands · read-only</span><div class="cmds">${cmds.map(GF.cmd).join('')}</div></div>` : '');

  T.render = function (root, o) {
    const c = o.c;
    T.c = c; T.scope = o.scope; T.k = c.id + ':' + o.scope;
    const G = (T.G = GF.buildChain(c, o.scope));
    const saved = LS.get(posKey()) || {};
    T.small = LS.get(smallKey()) || {};
    G.nodes.forEach((n) => { if (saved[n.id]) { n.x = saved[n.id][0]; n.y = saved[n.id][1]; } });
    T.sel = o.focus && G.byId[o.focus] ? o.focus : null; T.edge = null;
    T.issue = o.issue && G.issues.some((i) => i.id === o.issue) ? o.issue : null;
    if (T.issue) reveal(curIssue().path); else if (T.sel) reveal([T.sel]);
    root.innerHTML = `<div class="thead"><div style="display:flex;align-items:baseline;gap:18px"><div class="crumb">03 / Topology / <b>Chain</b></div>
      <div class="mono dim" style="font-size:11px">${esc(c.name)} <span class="faint">/</span> ${o.scope === 'all' ? 'all namespaces' : 'ns/' + esc(o.scope)}</div></div>
      <div class="mono faint" style="font-size:10.5px">Scope follows the namespace filter · links are drawn only from API evidence</div></div>
      <div class="stagebar" id="stg"></div>
      <div class="pad" id="pad"><div class="world" id="world"><div id="lanes"></div><svg class="wires" id="wires"></svg><div id="nodes"></div></div>
      <div class="hud hud-tl" id="hudIss"></div><div class="hud hud-r" id="hudInsp"></div><div class="hud hud-b" id="hudBar"></div>
      <div class="hud minimap" id="mini"><canvas id="miniC"></canvas></div></div>`;
    bind();
    drawBar(); refresh();
    const r = el('pad').getBoundingClientRect(), all = G.nodes.filter(vis);
    if (T.issue) tracePath(curIssue(), true);
    else if (T.sel) { const n = G.byId[T.sel], I = insets(); Object.assign(T.v, { k: 1, x: I.l + (r.width - I.l - I.r) / 2 - n.x - W / 2, y: I.t + (r.height - I.t - I.b) / 2 - n.y - H / 2 }); }
    else if (o.stage && all.some((n) => n.sk === o.stage)) Object.assign(T.v, viewFor(all.filter((n) => n.sk === o.stage), 1, 0.35));
    else if (T.views[T.k]) Object.assign(T.v, T.views[T.k]);
    else if (all.length) {
      const t = viewFor(all, 1.05, 0.2);
      if (t.k < 0.5) { const I = insets(), y0 = Math.min(...all.map((n) => n.y)), y1 = Math.max(...all.map((n) => n.y + H)); t.k = 0.5; t.x = I.l + 16 - Math.min(...all.map((n) => n.x)) * 0.5; t.y = I.t + (r.height - I.t - I.b) / 2 - ((y0 + y1) / 2) * 0.5; }
      Object.assign(T.v, t);
    }
    applyView();
  };

  function refresh() { drawStages(); drawLanes(); drawNodes(); drawWires(); drawIssues(); drawInspector(); drawMini(); }
  function reveal(ids) {
    let ch = false;
    ids.forEach((id) => {
      const n = T.G.byId[id];
      if (!n || vis(n)) return;
      if (n.lane === 'infra') T.layers.infra = true; else if (n.aws) T.layers.aws = true; else T.layers.cfg = true;
      ch = true;
    });
    if (ch && el('hudBar')) drawBar();
    return ch;
  }

  function drawStages() {
    const G = T.G, path = pathSet(), iss = curIssue(), root = iss && G.byId[iss.root];
    el('stg').innerHTML = STAGES.map((s, i) => {
      const ns = G.nodes.filter((n) => n.sk === s.k && vis(n));
      const sev = worst(...ns.map((n) => (n.sev === 'unk' ? 'warn' : n.sev))), bad = ns.filter((n) => n.sev !== 'ok').length;
      const hit = path && ns.some((n) => path.has(n.id)), isRoot = root && root.sk === s.k;
      return `<button class="stg ${sev}${hit ? ' hit' : ''}${isRoot ? ' root' : ''}${ns.length ? '' : ' off'}" data-stage="${s.k}" title="Center ${s.l}">
        <div class="ix"><span class="ixn">${pad2(i + 1)}${GF.icon(s.ic, 'sm')}</span>${isRoot ? '<em>ROOT</em>' : hit ? '<em style="color:var(--bone-3)">PATH</em>' : ''}</div>
        <div class="nm">${s.l}</div><div class="ct">${ns.length}<small class="${bad ? (sev === 'crit' ? 't-crit' : 't-warn') : ''}">${bad ? bad + ' ALERT' : ns.length ? 'OK' : '—'}</small></div></button>`;
    }).join('');
  }

  function drawLanes() {
    const G = T.G, cfg = G.nodes.filter((n) => n.lane === 'cfg' && vis(n)), inf = G.nodes.filter((n) => n.lane === 'infra' && vis(n));
    const L = [[0, G.top - 30, 'Request chain · namespace → internet edge']];
    if (cfg.length) L.push([Math.min(...cfg.map((n) => n.x0)), Math.min(...cfg.map((n) => n.y0)) - 30, 'Attachments · config · scaling · certificates']);
    if (inf.length) L.push([Math.min(...inf.map((n) => n.x0)), Math.min(...inf.map((n) => n.y0)) - 30, 'Placement · node · subnet · vpc']);
    el('lanes').innerHTML = L.map(([x, y, t]) => `<div class="lane-label" style="left:${x}px;top:${y}px">// ${t}</div>`).join('');
  }

  function drawNodes() {
    const G = T.G, path = pathSet(), iss = curIssue();
    el('nodes').innerHTML = G.nodes.filter(vis).map((n) => {
      const cls = ['n', n.sev, n.scope && 'scope', n.unk && 'unk', n.lane !== 'main' && 'lane', T.sel === n.id && 'sel', path && path.has(n.id) && 'on', iss && iss.root === n.id && 'root'].filter(Boolean).join(' ');
      const hop = n.lane === 'main' ? pad2(n.col + 1) : n.lane === 'cfg' ? '+' : '↓', k = (n.lane === 'main' ? hop + ' · ' : hop + ' ') + kindL(n.kind);
      const short = n.kind === 'Pod' && n.t.split('-').length > 2 ? '…' + n.t.split('-').slice(-2).join('-') : n.t, small = !!T.small[n.id];
      const tg = `<button class="tg" data-tg="${esc(n.id)}" title="${small ? 'Expand to card' : 'Shrink to icon'} (double-click)" aria-label="${small ? 'Expand' : 'Shrink'} ${esc(n.t)}">${small ? '+' : '−'}</button>`;
      if (small) {
        return `<div class="${cls} small" data-id="${esc(n.id)}" style="left:${box(n).x}px;top:${n.y}px" title="${esc(kindL(n.kind))} · ${esc(n.t)} · ${esc(n.s)}">
          <span class="hop">${hop}</span>${tg}<span class="sic">${GF.icon(n.kind)}</span><span class="sk">${esc(GF.ABBR[n.kind] || kindL(n.kind))}</span><span class="cap">${esc(short)}</span></div>`;
      }
      return `<div class="${cls}" data-id="${esc(n.id)}" style="left:${n.x}px;top:${n.y}px"><div class="k"><span class="kk">${esc(k)}</span><span class="tag">${esc(n.tag || (n.aws ? 'aws' : n.ns || ''))}</span>${tg}</div>
        <div class="row"><span class="av" title="${esc(kindL(n.kind))}">${GF.icon(n.kind)}</span><div class="tx"><div class="t" title="${esc(n.t)}"><span class="fl">${esc(mid(n.t))}</span><span class="sh">${esc(short)}</span></div><div class="s">${esc(n.s)}</div></div></div></div>`;
    }).join('');
    T.els = {};
    el('nodes').querySelectorAll('.n').forEach((d) => { T.els[d.dataset.id] = d; });
    el('pad').classList.toggle('tracing', !!path);
  }

  // Middle ellipsis keeps the unique tail (pod hash, "-service") visible in a card.
  function mid(t) {
    if (t.length <= 19) return t;
    const parts = t.split('-'), tail = parts.length > 2 && (parts.slice(-2).join('-')).length <= 9 ? parts.slice(-2).join('-') : parts.length > 1 ? parts[parts.length - 1].slice(-9) : t.slice(-8);
    return t.slice(0, Math.max(4, 18 - tail.length)) + '…' + tail;
  }
  const box = (n) => (T.small[n.id] ? { x: n.x + (W - SW) / 2, y: n.y, w: SW, h: H } : { x: n.x, y: n.y, w: W, h: H });
  function geo(A, B) {
    const a = box(A), b = box(B), ax = a.x + a.w / 2, ay = a.y + H / 2, bx = b.x + b.w / 2, by = b.y + H / 2, dx = bx - ax, dy = by - ay;
    if (Math.abs(dy) > Math.abs(dx) * 0.8 && Math.abs(dy) > H + 10) {
      const s = dy > 0 ? 1 : -1, sy = s > 0 ? a.y + H : a.y, ty = s > 0 ? b.y : b.y + H, c = Math.max(28, Math.abs(ty - sy) / 2) * s;
      return { d: `M${ax},${sy}C${ax},${sy + c} ${bx},${ty - c} ${bx},${ty}`, mx: (ax + bx) / 2, my: (sy + ty) / 2 };
    }
    const s = dx >= 0 ? 1 : -1, sx = s > 0 ? a.x + a.w : a.x, tx = s > 0 ? b.x : b.x + b.w, c = Math.max(30, Math.abs(tx - sx) / 2) * s;
    return { d: `M${sx},${ay}C${sx + c},${ay} ${tx - c},${by} ${tx},${by}`, mx: (sx + tx) / 2, my: (ay + by) / 2 };
  }

  function drawWires() {
    const G = T.G, path = pathSet(), svg = el('wires'), vs = G.nodes.filter(vis);
    if (!svg) return;
    if (!vs.length) { svg.innerHTML = ''; return; }
    const x0 = Math.min(...vs.map((n) => n.x)) - 300, y0 = Math.min(...vs.map((n) => n.y)) - 300;
    const x1 = Math.max(...vs.map((n) => n.x)) + W + 300, y1 = Math.max(...vs.map((n) => n.y)) + H + 300;
    svg.style.left = x0 + 'px'; svg.style.top = y0 + 'px';
    svg.setAttribute('width', x1 - x0); svg.setAttribute('height', y1 - y0);
    let out = '', txt = '';
    G.edges.forEach((e, i) => {
      const A = G.byId[e.a], B = G.byId[e.b];
      if (!vis(A) || !vis(B)) return;
      const g = geo(A, B), on = path ? path.has(A.id) && path.has(B.id) : !!T.sel && (T.sel === A.id || T.sel === B.id);
      const mk = on && e.st === 'ok' ? 'sig' : e.st;
      out += `<path class="hit" data-e="${i}" d="${g.d}"><title>${esc(e.ev)}</title></path><path class="w ${e.st}${on ? ' on' : ''}${T.edge === i ? ' esel on' : ''}" d="${g.d}" marker-end="url(#mk-${mk})"/>`;
      if (e.st === 'unk') txt += `<text x="${g.mx}" y="${g.my - 7}" text-anchor="middle">NO EVIDENCE</text>`;
    });
    const defs = ['ok', 'warn', 'crit', 'unk', 'sig'].map((k) => `<marker id="mk-${k}" viewBox="0 0 8 8" refX="7.5" refY="4" markerWidth="6" markerHeight="6" orient="auto"><path d="M0,0L8,4L0,8z" class="mk ${k}"/></marker>`).join('');
    svg.innerHTML = `<defs>${defs}</defs><g transform="translate(${-x0},${-y0})">${out}${txt}</g>`;
  }

  function drawIssues() {
    const G = T.G, list = G.issues.slice().sort((a, b) => RANK[b.sev] - RANK[a.sev]);
    const vs = G.nodes.filter(vis), links = G.edges.filter((e) => vis(G.byId[e.a]) && vis(G.byId[e.b])).length;
    el('hudIss').innerHTML = `<div class="hh"><div style="display:flex;justify-content:space-between;align-items:center"><span class="lbl">Issue paths · ${list.length}</span>
      <button class="btn sm ghost" data-act="hudIss">${T.hudIss ? 'Hide' : 'Show'}</button></div>
      <div class="ttl">${esc(T.c.name)} <span>/ ${T.scope === 'all' ? 'all namespaces' : 'ns/' + esc(T.scope)}</span></div><div class="ct">${vs.length} objects · ${links} evidence links</div></div>
      ${T.hudIss ? `<div class="iss-list">${list.length ? list.map((i) => `<button class="iss${T.issue === i.id ? ' on' : ''}" data-issue="${i.id}">
        <span class="pill ${i.sev}">${SEV[i.sev]}</span><span class="lbl" style="margin-left:8px">breaks at ${esc(stageOf(i))}</span>
        <div class="tt">${esc(i.title)}</div><div class="pp">${i.path.filter((id) => G.byId[id]).length} hops · ${T.issue === i.id ? 'tracing · click to clear' : 'click to trace'}</div></button>`).join('')
        : '<div class="iss-none">No issue paths in this scope. Every resolved link is nominal.</div>'}</div>
      <div class="legend">${[['ok', 'nominal'], ['warn', 'degraded'], ['crit', 'failing · live'], ['unk', 'no evidence']].map(([k, l]) =>
        `<span class="lg"><svg viewBox="0 0 26 8"><path class="w ${k}" d="M0,4H26" style="fill:none;stroke-width:1.6;stroke:${k === 'ok' ? '#6a685f' : k === 'warn' ? '#f4b740' : k === 'crit' ? '#ff4b3a' : '#858277'};${k === 'crit' ? 'stroke-dasharray:6 5' : k === 'unk' ? 'stroke-dasharray:2 5' : ''}"/></svg>${l}</span>`).join('')}</div>
      <div class="hint"><b>drag</b> nodes or space · <b>⌘-scroll</b>/pinch zoom · <b>F</b> fit · <b>Esc</b> clear</div>` : ''}`;
  }

  const hopBtn = (o, mark, sub) => `<button class="hop ${o.sev}" data-sel="${esc(o.id)}"><span class="hi">${mark}</span><span><div class="hn">${GF.icon(o.kind, 'sm')} ${esc(kindL(o.kind))} · ${esc(o.t)}</div><div class="he">${esc(sub)}</div></span></button>`;
  const head = (lbl, sev, kind) => `<div class="insp-k"><span class="lbl ilbl">${kind ? GF.icon(kind) : ''}${lbl}</span><span style="display:flex;gap:6px;align-items:center">${sev ? `<span class="pill ${sev}">${SEV[sev]}</span>` : ''}<button class="btn sm ghost" data-act="close" title="Close (Esc)">✕</button></span></div>`;

  function nodeView(n) {
    const G = T.G, ins = [], outs = [];
    G.edges.forEach((e) => { if (e.b === n.id && vis(G.byId[e.a])) ins.push(e); if (e.a === n.id && vis(G.byId[e.b])) outs.push(e); });
    const mark = (e) => (e.st === 'unk' ? '??' : e.st === 'ok' ? '—' : '▲');
    const issues = G.issues.filter((i) => i.path.includes(n.id));
    const pos = n.lane === 'main' ? `Hop <b>${pad2(n.col + 1)}</b> of 10 · ${STAGES[n.col].l}` : n.lane === 'cfg' ? 'Attachment lane' : 'Placement lane';
    return `<div class="insp-h">${head(esc(kindL(n.kind)), n.sev, n.kind)}<div class="insp-t">${esc(n.t)}</div><div class="insp-p">${pos}${n.ns ? ' · ns/' + esc(n.ns) : ''}</div></div>
      <dl class="kv">${(n.facts || []).map(([k, v]) => `<dt>${esc(k)}</dt><dd>${esc(v)}</dd>`).join('')}</dl>
      ${issues.length ? `<div class="insp-s"><span class="lbl">On issue path</span>${issues.map((i) => `<button class="hop ${i.sev}" data-issue="${i.id}"><span class="hi">${i.root === n.id ? 'RT' : '··'}</span><span><div class="hn">${esc(i.title)}</div><div class="he">${T.issue === i.id ? 'tracing' : 'click to trace'}</div></span></button>`).join('')}</div>` : ''}
      <div class="insp-s"><span class="lbl">Links in · ${ins.length}</span>${ins.length ? ins.map((e) => hopBtn(G.byId[e.a], mark(e), e.ev)).join('') : '<p class="dim">Start of the chain.</p>'}</div>
      <div class="insp-s"><span class="lbl">Links out · ${outs.length}</span>${outs.length ? outs.map((e) => hopBtn(G.byId[e.b], mark(e), e.ev)).join('') : '<p class="dim">No further evidence-backed links.</p>'}</div>
      ${cmdBlock(n.cmds)}`;
  }

  function edgeView(e) {
    const A = T.G.byId[e.a], B = T.G.byId[e.b];
    return `<div class="insp-h">${head('Evidence link', e.st)}<div class="insp-t">${esc(A.t)} <span class="dim">→</span> ${esc(B.t)}</div><div class="insp-p">${esc(kindL(A.kind))} → ${esc(kindL(B.kind))}</div></div>
      <div class="insp-s"><span class="lbl">Why these are linked</span><p>${esc(e.ev)}</p>${e.st === 'unk' ? '<p class="dim">This link is dashed because the evidence is missing. Goldfish never infers a connection the API did not return.</p>' : ''}</div>
      <div class="insp-s"><span class="lbl">Ends</span>${hopBtn(A, 'A', A.s)}${hopBtn(B, 'B', B.s)}</div>`;
  }

  function issueView(i) {
    const hops = i.path.map((id) => T.G.byId[id]).filter(Boolean);
    return `<div class="insp-h">${head('Issue path', i.sev)}<div class="insp-t">${esc(i.title)}</div><div class="insp-p">Breaks at <b>${esc(stageOf(i))}</b> · ${hops.length} hops traced</div></div>
      <div class="insp-s"><span class="lbl">Sequence</span>${hops.map((n, ix) => hopBtn(n, n.id === i.root ? 'RT' : pad2(ix + 1), n.s)).join('')}</div>
      <div class="insp-s"><span class="lbl">Impact</span><p>${esc(i.impact)}</p></div>
      <div class="insp-s"><span class="lbl">Next step</span><p>${esc(i.next)}</p></div>${cmdBlock(i.cmds)}
      <div class="insp-s"><button class="btn" data-act="clearIssue">Clear trace</button></div>`;
  }

  function drawInspector() {
    const h = el('hudInsp');
    h.style.display = inspOpen() ? '' : 'none';
    if (!inspOpen()) return;
    h.innerHTML = T.edge != null ? edgeView(T.G.edges[T.edge]) : T.sel && T.G.byId[T.sel] ? nodeView(T.G.byId[T.sel]) : issueView(curIssue());
  }

  function drawBar() {
    const L = T.layers;
    el('hudBar').innerHTML = `<button class="btn sm ghost" data-act="zout" title="Zoom out (-)">−</button><span class="zv" id="zv">${Math.round(T.v.k * 100)}%</span><button class="btn sm ghost" data-act="zin" title="Zoom in (+)">+</button>
      <button class="btn sm" data-act="fit" title="Fit everything (F)">Fit</button><button class="btn sm" data-act="rechain" title="Move every node back to the chain layout">Re-chain</button>
      <button class="btn sm" data-act="sizeall" title="Shrink every visible node to its icon, or expand them back to cards">${allSmall() ? 'Expand all' : 'Shrink all'}</button><span class="sep"></span>
      <button class="btn sm${L.cfg ? ' on' : ''}" data-layer="cfg">K8s config</button><button class="btn sm${L.infra ? ' on' : ''}" data-layer="infra">Placement</button><button class="btn sm${L.aws ? ' on' : ''}" data-layer="aws">AWS edge</button>
      <span class="sep"></span><button class="btn sm${T.mini ? ' on' : ''}" data-act="mini">Map</button>`;
  }

  /* ---------- camera ---------- */
  function applyView() {
    const v = T.v, w = el('world'), pad = el('pad');
    if (!w) return;
    w.style.transform = `translate(${v.x}px,${v.y}px) scale(${v.k})`;
    pad.classList.toggle('lod', v.k < 0.7);
    const a = 24 * v.k, b = 120 * v.k, p = `${v.x}px ${v.y}px`;
    pad.style.backgroundSize = `${a}px ${a}px, ${b}px ${b}px, ${b}px ${b}px`;
    pad.style.backgroundPosition = `${p}, ${p}, ${p}`;
    const z = el('zv');
    if (z) z.textContent = Math.round(v.k * 100) + '%';
    drawMini();
  }
  const insets = () => ({ l: T.hudIss ? 284 : 24, r: inspOpen() ? 340 : 24, t: 28, b: 70 });
  function viewFor(ns, maxK, minK) {
    if (!ns.length) return Object.assign({}, T.v);
    const r = el('pad').getBoundingClientRect(), I = insets();
    const x0 = Math.min(...ns.map((n) => n.x)), y0 = Math.min(...ns.map((n) => n.y));
    const x1 = Math.max(...ns.map((n) => n.x + W)), y1 = Math.max(...ns.map((n) => n.y + H));
    const aw = Math.max(200, r.width - I.l - I.r), ah = Math.max(160, r.height - I.t - I.b);
    const k = clamp(Math.min(aw / (x1 - x0 + 40), ah / (y1 - y0 + 40)), minK, maxK);
    return { k, x: I.l + aw / 2 - ((x0 + x1) / 2) * k, y: I.t + ah / 2 - ((y0 + y1) / 2) * k };
  }
  function animateTo(t) {
    const s = Object.assign({}, T.v), t0 = performance.now();
    cancelAnimationFrame(T.raf);
    const step = (now) => {
      const p = Math.min(1, (now - t0) / 280), e = 1 - Math.pow(1 - p, 3);
      T.v.x = s.x + (t.x - s.x) * e; T.v.y = s.y + (t.y - s.y) * e; T.v.k = s.k + (t.k - s.k) * e;
      applyView();
      if (p < 1) T.raf = requestAnimationFrame(step); else saveView();
    };
    T.raf = requestAnimationFrame(step);
  }
  function fit(ids) {
    const ns = (ids ? ids.map((id) => T.G.byId[id]).filter(Boolean) : T.G.nodes).filter(vis);
    if (ns.length) animateTo(viewFor(ns, ids ? 1 : 1.05, ids ? 0.35 : 0.2));
  }
  function centerOn(id, k) {
    const n = T.G.byId[id];
    if (!n) return;
    const r = el('pad').getBoundingClientRect(), I = insets(), kk = k || T.v.k;
    animateTo({ k: kk, x: I.l + (r.width - I.l - I.r) / 2 - (n.x + W / 2) * kk, y: I.t + (r.height - I.t - I.b) / 2 - (n.y + H / 2) * kk });
  }
  function zoomAt(cx, cy, f) {
    const r = el('pad').getBoundingClientRect(), v = T.v, k = clamp(v.k * f, 0.2, 2.4), px = cx - r.left, py = cy - r.top;
    v.x = px - ((px - v.x) / v.k) * k; v.y = py - ((py - v.y) / v.k) * k; v.k = k;
    applyView();
  }
  const zoomMid = (f) => { const r = el('pad').getBoundingClientRect(); zoomAt(r.left + r.width / 2, r.top + r.height / 2, f); saveView(); };
  const saveView = () => { if (T.k) T.views[T.k] = Object.assign({}, T.v); };

  function drawMini() {
    const mbox = el('mini'), cv = el('miniC');
    if (!mbox || !T.G) return;
    mbox.style.display = T.mini ? '' : 'none';
    if (!T.mini) return;
    const dpr = window.devicePixelRatio || 1, cw = mbox.clientWidth, chh = mbox.clientHeight;
    if (cv.width !== cw * dpr || cv.height !== chh * dpr) { cv.width = cw * dpr; cv.height = chh * dpr; }
    const g = cv.getContext('2d');
    g.setTransform(dpr, 0, 0, dpr, 0, 0); g.clearRect(0, 0, cw, chh);
    const ns = T.G.nodes.filter(vis);
    if (!ns.length) return;
    const r = el('pad').getBoundingClientRect(), v = T.v;
    const vx0 = -v.x / v.k, vy0 = -v.y / v.k, vx1 = vx0 + r.width / v.k, vy1 = vy0 + r.height / v.k;
    if (!T.mmLock || !T.mm) {
      const x0 = Math.min(vx0, ...ns.map((n) => n.x)) - 40, y0 = Math.min(vy0, ...ns.map((n) => n.y)) - 40;
      const x1 = Math.max(vx1, ...ns.map((n) => n.x + W)) + 40, y1 = Math.max(vy1, ...ns.map((n) => n.y + H)) + 40;
      const s = Math.min(cw / (x1 - x0), chh / (y1 - y0));
      T.mm = { x0, y0, s, ox: (cw - (x1 - x0) * s) / 2, oy: (chh - (y1 - y0) * s) / 2 };
    }
    const m = T.mm, path = pathSet();
    ns.forEach((n) => {
      g.fillStyle = n.id === T.sel ? '#d6f53d' : n.sev === 'crit' ? '#ff4b3a' : n.sev === 'warn' ? '#f4b740' : path && path.has(n.id) ? '#b8b5aa' : '#4b4a43';
      const bx = box(n);
      g.fillRect(m.ox + (bx.x - m.x0) * m.s, m.oy + (n.y - m.y0) * m.s, Math.max(2, bx.w * m.s), Math.max(1.5, H * m.s));
    });
    g.strokeStyle = '#eceae1'; g.lineWidth = 1;
    g.strokeRect(m.ox + (vx0 - m.x0) * m.s + 0.5, m.oy + (vy0 - m.y0) * m.s + 0.5, (vx1 - vx0) * m.s, (vy1 - vy0) * m.s);
  }

  /* ---------- interaction ---------- */
  function track(target, e, move, end) {
    target.setPointerCapture(e.pointerId);
    const up = (ev) => { target.removeEventListener('pointermove', move); target.removeEventListener('pointerup', up); target.removeEventListener('pointercancel', up); end(ev); };
    target.addEventListener('pointermove', move); target.addEventListener('pointerup', up); target.addEventListener('pointercancel', up);
  }
  let pend = 0;
  const schedule = () => { if (!pend) pend = requestAnimationFrame(() => { pend = 0; drawWires(); drawMini(); }); };
  const place = (n) => { const d = T.els[n.id]; if (d) { d.style.left = box(n).x + 'px'; d.style.top = n.y + 'px'; } };
  const smallKey = () => 'goldfish.pad.small.v1:' + T.k;
  const allSmall = () => { const vs = T.G.nodes.filter(vis); return vs.length > 0 && vs.every((n) => T.small[n.id]); };
  function resize(ids, force) {
    ids.forEach((id) => { const on = force == null ? !T.small[id] : force; if (on) T.small[id] = 1; else delete T.small[id]; });
    LS.set(smallKey(), T.small);
    drawNodes(); drawWires(); drawMini(); drawBar();
  }
  function savePos(n) { const s = LS.get(posKey()) || {}; s[n.id] = [n.x, n.y]; LS.set(posKey(), s); }

  function setSel(id, edge) {
    T.sel = id || null; T.edge = edge == null ? null : edge;
    Object.keys(T.els).forEach((k) => T.els[k].classList.toggle('sel', k === T.sel));
    drawWires(); drawInspector(); drawMini();
  }
  function setIssue(id) {
    T.issue = T.issue === id ? null : id; T.sel = null; T.edge = null;
    const i = curIssue();
    if (i) reveal(i.path);
    refresh();
    if (i) tracePath(i);
  }
  function tracePath(i, now) {
    const ns = i.path.map((id) => T.G.byId[id]).filter((n) => n && vis(n)), t = viewFor(ns, 1, 0.2), root = T.G.byId[i.root];
    if (t.k < 0.45 && root) {
      const r = el('pad').getBoundingClientRect(), I = insets();
      Object.assign(t, { k: 0.6, x: I.l + (r.width - I.l - I.r) / 2 - (root.x + W / 2) * 0.6, y: I.t + (r.height - I.t - I.b) / 2 - (root.y + H / 2) * 0.6 });
    }
    if (now) Object.assign(T.v, t); else animateTo(t);
  }
  function jump(id) {
    reveal([id]);
    T.sel = id; T.edge = null;
    refresh(); centerOn(id, Math.max(T.v.k, 0.85));
  }
  function rechain() {
    LS.del(posKey());
    const from = T.G.nodes.map((n) => [n, n.x, n.y]), t0 = performance.now();
    const step = (now) => {
      const p = Math.min(1, (now - t0) / 320), e = 1 - Math.pow(1 - p, 3);
      from.forEach(([n, x, y]) => { n.x = Math.round(x + (n.x0 - x) * e); n.y = Math.round(y + (n.y0 - y) * e); place(n); });
      drawWires(); drawMini();
      if (p < 1) requestAnimationFrame(step); else fit();
    };
    requestAnimationFrame(step);
  }

  function onDown(e) {
    if (e.button !== 0 || e.target.closest('.hud') || e.target.closest('.tg')) return;
    const pad = el('pad'), hit = e.target.closest('.hit'), nEl = e.target.closest('.n');
    if (hit) { setSel(null, +hit.dataset.e); return; }
    const sx = e.clientX, sy = e.clientY;
    let moved = false;
    if (nEl) {
      const n = T.G.byId[nEl.dataset.id], ox = n.x, oy = n.y;
      if (T.sel !== n.id || T.edge != null) setSel(n.id);
      track(nEl, e, (ev) => {
        const dx = ev.clientX - sx, dy = ev.clientY - sy;
        if (!moved && Math.abs(dx) + Math.abs(dy) < 4) return;
        if (!moved) { moved = true; nEl.classList.add('dragging'); }
        n.x = Math.round(ox + dx / T.v.k); n.y = Math.round(oy + dy / T.v.k); place(n); schedule();
      }, () => { nEl.classList.remove('dragging'); if (moved) { savePos(n); drawWires(); drawMini(); } });
      return;
    }
    const ox = T.v.x, oy = T.v.y;
    track(pad, e, (ev) => {
      const dx = ev.clientX - sx, dy = ev.clientY - sy;
      if (!moved && Math.abs(dx) + Math.abs(dy) < 4) return;
      if (!moved) { moved = true; pad.classList.add('panning'); }
      T.v.x = ox + dx; T.v.y = oy + dy; applyView();
    }, () => { pad.classList.remove('panning'); if (moved) saveView(); else if (T.sel || T.edge != null) setSel(null); });
  }

  function onWheel(e) {
    if (e.target.closest('.hud')) return;
    e.preventDefault();
    const m = e.deltaMode === 1 ? 16 : 1;
    if (e.ctrlKey || e.metaKey) zoomAt(e.clientX, e.clientY, Math.exp(-clamp(e.deltaY * m, -60, 60) * 0.006));
    else { T.v.x -= e.deltaX * m; T.v.y -= e.deltaY * m; applyView(); }
    clearTimeout(T.wt); T.wt = setTimeout(saveView, 200);
  }

  function onClick(e) {
    const b = e.target.closest('[data-act],[data-layer],[data-issue],[data-sel],[data-tg]');
    if (!b || !el('pad').contains(b)) return;
    const d = b.dataset;
    if (d.layer) { T.layers[d.layer] = !T.layers[d.layer]; if (T.sel && !vis(T.G.byId[T.sel])) T.sel = null; T.edge = null; drawBar(); refresh(); return; }
    if (d.tg) { T.tgAt = performance.now(); T.tgId = d.tg; return resize([d.tg]); }
    if (d.issue) return setIssue(d.issue);
    if (d.sel) return jump(d.sel);
    const acts = {
      zin: () => zoomMid(1.2), zout: () => zoomMid(1 / 1.2), fit: () => fit(), rechain,
      mini: () => { T.mini = !T.mini; drawBar(); drawMini(); },
      hudIss: () => { T.hudIss = !T.hudIss; drawIssues(); },
      close: () => { if (T.sel || T.edge != null) setSel(null); else setIssue(T.issue); },
      clearIssue: () => setIssue(T.issue),
      sizeall: () => resize(T.G.nodes.filter(vis).map((n) => n.id), !allSmall()),
    };
    if (acts[d.act]) acts[d.act]();
  }

  function bind() {
    const pad = el('pad'), mini = el('mini');
    pad.addEventListener('pointerdown', onDown);
    pad.addEventListener('wheel', onWheel, { passive: false });
    pad.addEventListener('click', onClick);
    pad.addEventListener('gesturestart', (e) => { e.preventDefault(); T.g0 = T.v.k; });
    pad.addEventListener('gesturechange', (e) => { e.preventDefault(); zoomAt(e.clientX, e.clientY, (T.g0 * e.scale) / T.v.k); });
    pad.addEventListener('dblclick', (e) => {
      const n = e.target.closest('.n');
      if (e.target.closest('.hud') || e.target.closest('.tg')) return;
      // The second click of a double-click on a toggle must not toggle again or fit the view.
      if (performance.now() - (T.tgAt || 0) < 450 && (!n || n.dataset.id === T.tgId)) return;
      if (n) resize([n.dataset.id]); else fit();
    });
    el('stg').addEventListener('click', (e) => {
      const b = e.target.closest('[data-stage]');
      if (b) fit(T.G.nodes.filter((n) => n.sk === b.dataset.stage && vis(n)).map((n) => n.id));
    });
    mini.addEventListener('pointerdown', (e) => {
      e.stopPropagation();
      const go = (ev) => {
        const m = T.mm, b = mini.getBoundingClientRect(), r = el('pad').getBoundingClientRect();
        if (!m) return;
        const wx = (ev.clientX - b.left - m.ox) / m.s + m.x0, wy = (ev.clientY - b.top - m.oy) / m.s + m.y0;
        T.v.x = r.width / 2 - wx * T.v.k; T.v.y = r.height / 2 - wy * T.v.k; applyView();
      };
      T.mmLock = true; go(e);
      track(mini, e, go, () => { T.mmLock = false; saveView(); drawMini(); });
    });
  }

  T.onKey = function (e) {
    if (!el('pad') || !T.G) return false;
    const k = e.key;
    if (k === 'f' || k === 'F') fit();
    else if (k === '0') zoomMid(1 / T.v.k);
    else if (k === '=' || k === '+') zoomMid(1.2);
    else if (k === '-') zoomMid(1 / 1.2);
    else if (k === 'Escape') { if (T.sel || T.edge != null) setSel(null); else if (T.issue) setIssue(T.issue); else return false; }
    else if (T.sel && k.indexOf('Arrow') === 0) {
      const n = T.G.byId[T.sel], d = e.shiftKey ? 40 : 8;
      if (k === 'ArrowLeft') n.x -= d; if (k === 'ArrowRight') n.x += d; if (k === 'ArrowUp') n.y -= d; if (k === 'ArrowDown') n.y += d;
      place(n); drawWires(); drawMini(); savePos(n);
    } else return false;
    return true;
  };
  T.resize = () => { if (el('pad')) drawMini(); };

  /* ---------- compare clusters ---------- */
  T.renderCompare = function (root) {
    const cols = GF.clusters.map((c) => ({ c, G: GF.buildChain(c, 'all'), F: GF.flat(c) }));
    const wl = {};
    cols.forEach(({ c, F }) => F.wls.forEach((w) => { (wl[w.ns + '/' + w.n] = wl[w.ns + '/' + w.n] || {})[c.id] = w; }));
    const cell = ({ c, G }, s) => {
      const ns = G.nodes.filter((n) => n.sk === s.k);
      if (!ns.length) return '<td class="m faint">— none</td>';
      const sev = worst(...ns.map((n) => (n.sev === 'unk' ? 'warn' : n.sev))), bad = ns.filter((n) => n.sev !== 'ok').length;
      return `<td class="cell-st"><button class="st ${sev === 'ok' ? '' : sev}" data-cmp="${esc(c.id)}" data-stage="${s.k}" title="Open ${esc(c.name)} at ${s.l}">${ns.length} · ${bad ? bad + ' alert' + (bad > 1 ? 's' : '') : 'nominal'}</button></td>`;
    };
    root.innerHTML = `<div class="thead"><div class="crumb">03 / Topology / <b>Compare clusters</b></div><div class="mono faint" style="font-size:10.5px">${cols.length} registered clusters · same chain, side by side</div></div>
      <div class="page"><div class="note"><b>COMPARE</b><span>Each cell is the worst state of that hop in that cluster. Click a cell to open the cluster's chain at that hop.</span></div>
      <table class="tbl cmp"><thead><tr><th>Hop</th>${cols.map(({ c }) => `<th>${esc(c.name)} <span class="faint">${esc(c.provider)} ${esc(c.version)} · ${esc(c.region)}</span></th>`).join('')}</tr></thead>
      <tbody>${STAGES.map((s, i) => `<tr><td class="m">${pad2(i + 1)} · ${s.l}</td>${cols.map((x) => cell(x, s)).join('')}</tr>`).join('')}</tbody></table>
      <div class="h2">Workload drift · image and readiness</div>
      <table class="tbl"><thead><tr><th>Workload</th>${cols.map(({ c }) => `<th>${esc(c.name)}</th>`).join('')}</tr></thead>
      <tbody>${Object.keys(wl).sort().map((k) => `<tr><td class="m name">${esc(k)}</td>${cols.map(({ c }) => { const w = wl[k][c.id]; return w ? `<td class="m"><span class="st ${w.sev === 'ok' ? '' : w.sev}">${esc(w.img.split(':').pop())} · ${w.ready}/${w.rep}</span></td>` : '<td class="m faint">— absent</td>'; }).join('')}</tr>`).join('')}</tbody></table></div>`;
  };
})();
