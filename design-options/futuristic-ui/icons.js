/* Goldfish object icons. 16 × 16 line glyphs, stroke = currentColor, so state colors apply. */
(function () {
  'use strict';
  const GF = (window.GF = window.GF || {});
  const dot = (x, y) => `<circle cx="${x}" cy="${y}" r="1.05" fill="currentColor" stroke="none"/>`;
  const I = {
    // dashed boundary with a label tab: a scope, not a running thing
    Namespace: '<rect x="2" y="3" width="12" height="10" rx="1.5" stroke-dasharray="2.2 1.6"/><path d="M4.6 6h3.2"/>',
    // circular rollout arrow around one replica
    Deployment: '<path d="M13.2 8.4A5.2 5.2 0 1 1 11.6 4.3"/><path d="M13.4 2.5v2.6h-2.6"/><rect x="6.1" y="6.1" width="3.8" height="3.8" rx=".5"/>',
    // ordered, numbered replicas
    StatefulSet: `<rect x="2.5" y="2.4" width="11" height="3" rx=".8"/><rect x="2.5" y="6.5" width="11" height="3" rx=".8"/><rect x="2.5" y="10.6" width="11" height="3" rx=".8"/>${dot(4.6, 3.9)}${dot(4.6, 8)}${dot(4.6, 12.1)}`,
    // the Kubernetes pod cube
    Pod: '<path d="M8 1.8l5.2 3v6.4L8 14.2l-5.2-3V4.8z"/><path d="M2.8 4.8L8 7.8l5.2-3M8 7.8v6.4"/>',
    // one stable address fanning out to many pods
    Service: '<circle cx="3.4" cy="8" r="1.6"/><circle cx="12.6" cy="3.4" r="1.4"/><circle cx="12.6" cy="8" r="1.4"/><circle cx="12.6" cy="12.6" r="1.4"/><path d="M5 8h6.2M4.8 7.2l6.5-3.3M4.8 8.8l6.5 3.3"/>',
    // address list; the hollow row is a not-ready endpoint
    EndpointSlice: `${dot(3.6, 4)}<path d="M6 4h7.6"/>${dot(3.6, 8)}<path d="M6 8h7.6"/><circle cx="3.6" cy="12" r="1.05"/><path d="M6 12h4.4"/>`,
    // traffic entering the cluster
    Ingress: '<path d="M9.4 2.5h3.1a1 1 0 0 1 1 1v9a1 1 0 0 1-1 1H9.4"/><path d="M2 8h8.6M7.6 5l3 3-3 3"/>',
    // health-checked target
    TargetGroup: '<circle cx="8" cy="8" r="5.4"/><circle cx="8" cy="8" r="2.1"/><path d="M8 1v2.4M8 12.6V15M1 8h2.4M12.6 8H15"/>',
    // host and path conditions filter requests
    ListenerRule: '<path d="M2.4 3h11.2L9.3 8.3v4.3l-2.6 1.3V8.3z"/>',
    // a balance: the application load balancer
    ALB: '<path d="M8 2.4v11.2M4.6 13.6h6.8M2.8 5h10.4"/><path d="M2.8 5L1.1 9h3.4zM13.2 5l-1.7 4h3.4z"/><circle cx="8" cy="2.6" r=".9"/>',
    // DNS
    Route53: '<circle cx="8" cy="8" r="6"/><path d="M2 8h12M8 2c1.8 1.7 2.7 3.7 2.7 6S9.8 12.3 8 14M8 2C6.2 3.7 5.3 5.7 5.3 8s.9 4.3 2.7 6"/>',
    // compute: the EC2 instance as a chip
    Node: '<rect x="4" y="4" width="8" height="8" rx="1"/><rect x="6.4" y="6.4" width="3.2" height="3.2"/><path d="M6 1.8V4M10 1.8V4M6 12v2.2M10 12v2.2M1.8 6H4M1.8 10H4M12 6h2.2M12 10h2.2"/>',
    // a CIDR block split into ranges
    Subnet: `<rect x="2" y="3" width="12" height="10" rx="1"/><path d="M2 8h12M8 3v10"/>${dot(5, 5.5)}`,
    // the private cloud boundary
    VPC: '<path d="M4.6 12.6h7a3 3 0 0 0 .5-6 4 4 0 0 0-7.6-1A3.4 3.4 0 0 0 4.6 12.6z"/><path d="M6.4 10h3.2"/>',
    // horizontal scaling: replicas pushed outward
    HPA: '<rect x="6.4" y="4.4" width="3.2" height="7.2" rx=".6"/><path d="M1.4 8h3.4M14.6 8h-3.4M3.3 6.1L1.4 8l1.9 1.9M12.7 6.1l1.9 1.9-1.9 1.9"/>',
    // configuration sliders
    ConfigMap: `<path d="M2.5 4h11M2.5 8h11M2.5 12h11"/><circle cx="6" cy="4" r="1.4" fill="#111110"/><circle cx="10.6" cy="8" r="1.4" fill="#111110"/><circle cx="5" cy="12" r="1.4" fill="#111110"/>`,
    // a key: values stay locked
    Secret: '<circle cx="5" cy="8" r="2.8"/><path d="M7.8 8H14.2M11.6 8v2.5M13.8 8v1.8"/>',
    // a persistent volume
    PVC: '<ellipse cx="8" cy="4" rx="5" ry="1.8"/><path d="M3 4v8c0 1 2.2 1.8 5 1.8s5-.8 5-1.8V4"/><path d="M3 8c0 1 2.2 1.8 5 1.8s5-.8 5-1.8"/>',
    // certificate rosette with a check
    ACM: '<circle cx="8" cy="6.4" r="4.1"/><path d="M5.8 9.8l-1 4.7L8 13l3.2 1.5-1-4.7"/><path d="M6.3 6.5l1.2 1.2 2.2-2.3"/>',
    // shield with a brick wall: the firewall
    WAF: '<path d="M8 1.8l5 1.9v4.1c0 3.2-2.1 5.6-5 6.4-2.9-.8-5-3.2-5-6.4V3.7z"/><path d="M5.2 6.6h5.6M5.2 9.2h5.6M8 6.6v2.6M6.4 9.2v2M9.6 9.2v2"/>',
  };
  I.DaemonSet = I.Deployment;
  GF.ICONS = I;
  GF.icon = (kind, cls) => `<svg class="ic${cls ? ' ' + cls : ''}" viewBox="0 0 16 16" aria-hidden="true">${I[kind] || I.Pod}</svg>`;
  GF.ABBR = { Namespace: 'NS', Deployment: 'DEPLOY', DaemonSet: 'DS', StatefulSet: 'STS', Pod: 'POD', Service: 'SVC', EndpointSlice: 'EPS', Ingress: 'ING',
    TargetGroup: 'TG', ListenerRule: 'RULE', ALB: 'ALB', Route53: 'R53', Node: 'NODE', Subnet: 'SUBNET', VPC: 'VPC', HPA: 'HPA', ConfigMap: 'CM', Secret: 'SECRET', PVC: 'PVC', ACM: 'CERT', WAF: 'WAF' };
})();
