/* Goldfish prototype data. One model feeds every page, so no page owns a copy. */
(function () {
  'use strict';
  const GF = (window.GF = window.GF || {});

  const prod = {
    id: 'prod-use1', name: 'prod-use1', provider: 'EKS', version: '1.30', region: 'us-east-1', account: '4821·····9017',
    context: 'arn:aws:eks:us-east-1:482100009017:cluster/prod-use1', server: 'https://9C1A…F3.gr7.us-east-1.eks.amazonaws.com',
    source: '~/.kube/config', auth: 'exec · aws eks get-token --profile prod',
    usage: { cpu: 61, mem: 78, pods: 21, ips: 81 },
    vpc: { id: 'vpc-0a71', cidr: '10.40.0.0/16' },
    subnets: [
      { id: 'subnet-0c1a', cidr: '10.40.12.0/22', az: 'us-east-1a', free: 212, total: 1019 },
      { id: 'subnet-0d2b', cidr: '10.40.16.0/22', az: 'us-east-1b', free: 18, total: 1019 },
      { id: 'subnet-0e3c', cidr: '10.40.20.0/22', az: 'us-east-1c', free: 640, total: 1019 },
    ],
    sgs: [
      { id: 'sg-0a1b', name: 'k8s-prodpublic', rules: 'in 443, 80 from 0.0.0.0/0', used: 'ALB k8s-prodpublic-9c1a4e' },
      { id: 'sg-0n0d', name: 'eks-cluster-sg-prod-use1', rules: 'in all from sg-0a1b · node to node', used: '4 nodes' },
    ],
    nodes: [
      { n: 'ip-10-40-12-31', az: 'us-east-1a', subnet: 'subnet-0c1a', type: 'm6i.xlarge', cpu: 46, mem: 58, pods: 21, cap: 58, age: '41d' },
      { n: 'ip-10-40-17-88', az: 'us-east-1b', subnet: 'subnet-0d2b', type: 'm6i.xlarge', cpu: 71, mem: 86, pods: 26, cap: 58, age: '41d', cond: 'EvictionThresholdMet (memory)' },
      { n: 'ip-10-40-21-140', az: 'us-east-1c', subnet: 'subnet-0e3c', type: 'm6i.large', cpu: 38, mem: 52, pods: 14, cap: 29, age: '18d' },
      { n: 'ip-10-40-13-9', az: 'us-east-1a', subnet: 'subnet-0c1a', type: 'c6i.large', cpu: 22, mem: 31, pods: 9, cap: 29, age: '6d' },
    ],
    albs: [{ n: 'k8s-prodpublic-9c1a4e', scheme: 'internet-facing', type: 'application', dns: 'k8s-prodpublic-9c1a4e-1187.us-east-1.elb.amazonaws.com',
      listeners: 'HTTP:80 → 301 · HTTPS:443', cert: '*.goldfish.dev', waf: 'prod-edge-acl', sg: 'sg-0a1b', azs: 'a · b · c', group: 'prod-public' }],
    certs: [
      { d: '*.goldfish.dev', days: 12, status: 'ISSUED', renewal: 'PENDING_VALIDATION', arn: 'arn:aws:acm:us-east-1:482100009017:certificate/7f3e…', used: 'k8s-prodpublic-9c1a4e' },
      { d: 'internal.goldfish.dev', days: 211, status: 'ISSUED', renewal: 'ELIGIBLE', arn: 'arn:aws:acm:us-east-1:482100009017:certificate/a90c…', used: '—' },
    ],
    wafs: [{ n: 'prod-edge-acl', rules: 14, blocked: 312, alb: 'k8s-prodpublic-9c1a4e' }],
    dns: [
      { n: 'api.goldfish.dev', type: 'A · alias', zone: 'goldfish.dev', alb: 'k8s-prodpublic-9c1a4e' },
      { n: 'shop.goldfish.dev', type: 'A · alias', zone: 'goldfish.dev', alb: 'k8s-prodpublic-9c1a4e' },
    ],
    ns: [
      { n: 'payments', age: '212d', wl: [
        { k: 'Deployment', n: 'payments-api', img: 'ghcr.io/goldfish/payments-api:2.14.1', rep: 3, age: '3d', strat: 'RollingUpdate 25%', lim: { cpu: '500m', mem: '768Mi' },
          pods: [
            { n: 'payments-api-7d9f-x2kq', node: 'ip-10-40-12-31', st: 'Running', cpu: 212, mem: 604, rs: 0, age: '3d' },
            { n: 'payments-api-7d9f-m8zt', node: 'ip-10-40-21-140', st: 'Running', cpu: 188, mem: 571, rs: 0, age: '3d' },
            { n: 'payments-api-7d9f-qq4c', node: 'ip-10-40-17-88', st: 'CrashLoopBackOff', why: 'OOMKilled', sev: 'crit', cpu: 0, mem: 768, rs: 7, age: '3d' },
          ],
          svc: { n: 'payments-api', type: 'ClusterIP', ip: '172.20.41.7', port: 80, tp: 8080 },
          hpa: { min: 2, max: 3, cur: 3, m: 'cpu', v: 88, t: 70 }, vpa: { mode: 'Off', rec: 'cpu 420m · mem 1.1Gi' },
          cm: [{ n: 'payments-config', keys: 6 }], sec: [{ n: 'payments-db', type: 'Opaque', keys: 3 }] },
        { k: 'Deployment', n: 'ledger-worker', img: 'ghcr.io/goldfish/ledger-worker:1.9.0', rep: 2, age: '11d', strat: 'RollingUpdate 25%', lim: { cpu: '250m', mem: '512Mi' },
          pods: [
            { n: 'ledger-worker-5c8b-ab12', node: 'ip-10-40-12-31', st: 'Running', cpu: 96, mem: 301, rs: 0, age: '11d' },
            { n: 'ledger-worker-5c8b-cd34', node: 'ip-10-40-17-88', st: 'Running', cpu: 104, mem: 344, rs: 1, age: '11d' },
          ],
          cm: [{ n: 'ledger-config', keys: 4 }], sec: [{ n: 'ledger-queue', type: 'Opaque', keys: 2 }] },
      ] },
      { n: 'checkout', age: '188d', wl: [
        { k: 'Deployment', n: 'checkout-web', img: 'ghcr.io/goldfish/checkout-web:5.2.0', rep: 2, age: '6d', strat: 'RollingUpdate 1', lim: { cpu: '400m', mem: '512Mi' },
          pods: [
            { n: 'checkout-web-66f4-p1aa', node: 'ip-10-40-21-140', st: 'Running', cpu: 140, mem: 288, rs: 0, age: '6d' },
            { n: 'checkout-web-66f4-p2bb', node: 'ip-10-40-13-9', st: 'Running', cpu: 133, mem: 279, rs: 0, age: '6d' },
          ],
          svc: { n: 'checkout-web', type: 'ClusterIP', ip: '172.20.77.12', port: 80, tp: 3000 },
          hpa: { min: 2, max: 6, cur: 2, m: 'cpu', v: 41, t: 70 }, cm: [{ n: 'checkout-flags', keys: 12 }] },
        { k: 'StatefulSet', n: 'cart-cache', img: 'redis:7.2-alpine', rep: 1, age: '60d', strat: 'OnDelete', lim: { cpu: '250m', mem: '1Gi' },
          pods: [{ n: 'cart-cache-0', node: 'ip-10-40-13-9', st: 'Running', cpu: 31, mem: 402, rs: 0, age: '60d' }],
          svc: { n: 'cart-cache', type: 'ClusterIP', ip: 'None (headless)', port: 6379, tp: 6379 },
          pvc: [{ n: 'data-cart-cache-0', size: '10Gi', cls: 'gp3', st: 'Bound', vol: 'pvc-1f0e…' }], sec: [{ n: 'cart-cache-auth', type: 'Opaque', keys: 1 }] },
      ] },
      { n: 'platform', age: '400d', wl: [
        { k: 'Deployment', n: 'aws-load-balancer-controller', img: 'public.ecr.aws/eks/aws-load-balancer-controller:v2.8.1', rep: 2, age: '40d', strat: 'RollingUpdate 25%', lim: { cpu: '200m', mem: '512Mi' },
          pods: [
            { n: 'aws-load-balancer-controller-58b9-k2l1', node: 'ip-10-40-12-31', st: 'Running', cpu: 18, mem: 96, rs: 0, age: '40d' },
            { n: 'aws-load-balancer-controller-58b9-p0z9', node: 'ip-10-40-21-140', st: 'Running', cpu: 21, mem: 101, rs: 0, age: '40d' },
          ],
          svc: { n: 'aws-load-balancer-webhook-service', type: 'ClusterIP', ip: '172.20.0.91', port: 443, tp: 9443 } },
        { k: 'Deployment', n: 'external-dns', img: 'registry.k8s.io/external-dns/external-dns:v0.14.2', rep: 1, age: '40d', strat: 'Recreate', lim: { cpu: '100m', mem: '128Mi' },
          pods: [{ n: 'external-dns-7c6d-q8r2', node: 'ip-10-40-13-9', st: 'Running', cpu: 4, mem: 38, rs: 0, age: '40d' }] },
        { k: 'Deployment', n: 'metrics-server', img: 'registry.k8s.io/metrics-server/metrics-server:v0.7.1', rep: 1, age: '40d', strat: 'RollingUpdate 25%', lim: { cpu: '100m', mem: '200Mi' },
          pods: [{ n: 'metrics-server-6d4c-77tq', node: 'ip-10-40-17-88', st: 'Running', cpu: 9, mem: 61, rs: 0, age: '40d' }],
          svc: { n: 'metrics-server', type: 'ClusterIP', ip: '172.20.12.4', port: 443, tp: 10250 } },
      ] },
    ],
    ing: [
      { ns: 'payments', n: 'payments', host: 'api.goldfish.dev', alb: 'k8s-prodpublic-9c1a4e',
        paths: [{ p: '/pay/*', svc: 'payments-api', port: 80, prio: 3, tg: { n: 'k8s-payments-paymenta-5e1f0c', ok: 2, tot: 3, type: 'ip', port: 8080 } }] },
      { ns: 'checkout', n: 'shop', host: 'shop.goldfish.dev', alb: 'k8s-prodpublic-9c1a4e',
        paths: [
          { p: '/*', svc: 'checkout-web', port: 80, prio: 5, tg: { n: 'k8s-checkout-checkout-a1b2c3', ok: 2, tot: 2, type: 'ip', port: 3000 } },
          { p: '/cart/*', svc: 'cart-api', port: 8080, prio: 4, tg: null },
        ] },
    ],
    events: [
      { t: '1m', type: 'Warning', reason: 'BackOff', obj: 'pod/payments-api-7d9f-qq4c', ns: 'payments', msg: 'Back-off restarting failed container api', id: 'pod:payments/payments-api-7d9f-qq4c' },
      { t: '2m', type: 'Warning', reason: 'OOMKilled', obj: 'pod/payments-api-7d9f-qq4c', ns: 'payments', msg: 'Container api exceeded its 768Mi memory limit (exit 137)', id: 'pod:payments/payments-api-7d9f-qq4c' },
      { t: '2m', type: 'Warning', reason: 'Unhealthy', obj: 'pod/payments-api-7d9f-qq4c', ns: 'payments', msg: 'Readiness probe failed: dial tcp 10.40.17.52:8080: connect: connection refused', id: 'pod:payments/payments-api-7d9f-qq4c' },
      { t: '9m', type: 'Normal', reason: 'SuccessfulRescale', obj: 'hpa/payments-api', ns: 'payments', msg: 'New size: 3; reason: cpu resource utilization above target', id: 'hpa:payments/payments-api' },
      { t: '14m', type: 'Warning', reason: 'FailedBuildModel', obj: 'ingress/shop', ns: 'checkout', msg: 'Failed build model due to services "cart-api" not found', id: 'ing:checkout/shop' },
      { t: '26m', type: 'Warning', reason: 'EvictionThresholdMet', obj: 'node/ip-10-40-17-88', ns: '', msg: 'Attempting to reclaim memory', id: 'node:ip-10-40-17-88' },
      { t: '48m', type: 'Normal', reason: 'SuccessfullyReconciled', obj: 'targetgroupbinding/k8s-payments-paymenta-5e1f0c', ns: 'payments', msg: 'Successfully reconciled', id: 'tg:k8s-payments-paymenta-5e1f0c' },
    ],
    issues: [
      { id: 'oom', sev: 'crit', ns: 'payments', root: 'pod:payments/payments-api-7d9f-qq4c',
        title: 'payments-api-7d9f-qq4c OOMKilled · CrashLoopBackOff',
        path: ['ns:payments', 'wl:payments/payments-api', 'pod:payments/payments-api-7d9f-qq4c', 'svc:payments/payments-api', 'eps:payments/payments-api', 'ing:payments/payments', 'tg:k8s-payments-paymenta-5e1f0c', 'rule:payments/payments/pay/*', 'alb:k8s-prodpublic-9c1a4e', 'dns:api.goldfish.dev', 'node:ip-10-40-17-88'],
        impact: '1 of 3 targets is unhealthy in k8s-payments-paymenta-5e1f0c. api.goldfish.dev/pay/* is served by 2 pods, and the HPA has no headroom left.',
        next: 'The container limit is 768Mi and the VPA recommends 1.1Gi. Raise the memory limit or roll back 2.14.1. The pod runs on ip-10-40-17-88, which is at 86% memory.',
        cmds: ['kubectl -n payments logs payments-api-7d9f-qq4c --previous --tail=200', 'kubectl -n payments describe pod payments-api-7d9f-qq4c', 'aws elbv2 describe-target-health --target-group-arn arn:aws:elasticloadbalancing:us-east-1:482100009017:targetgroup/k8s-payments-paymenta-5e1f0c/3b1d'] },
      { id: 'ing', sev: 'warn', ns: 'checkout', root: 'ing:checkout/shop',
        title: 'Ingress shop references missing service cart-api',
        path: ['svc:checkout/cart-api', 'ing:checkout/shop', 'alb:k8s-prodpublic-9c1a4e'],
        impact: 'aws-load-balancer-controller cannot build the model for group prod-public, so rule and target changes for every ingress in that group are blocked.',
        next: 'Create service cart-api in checkout or remove the /cart/* path from ingress shop.',
        cmds: ['kubectl -n checkout describe ingress shop', 'kubectl -n platform logs deploy/aws-load-balancer-controller --tail=100'] },
      { id: 'hpa', sev: 'warn', ns: 'payments', root: 'hpa:payments/payments-api',
        title: 'HPA payments-api pinned at max 3/3 · CPU 88% vs 70% target',
        path: ['hpa:payments/payments-api', 'wl:payments/payments-api'],
        impact: 'The deployment cannot scale out while one replica is crash-looping.',
        next: 'Fix the OOM first, then raise maxReplicas or the CPU request (500m).',
        cmds: ['kubectl -n payments describe hpa payments-api'] },
      { id: 'mem', sev: 'warn', ns: null, root: 'node:ip-10-40-17-88',
        title: 'Node ip-10-40-17-88 memory at 86% (threshold 75%)',
        path: ['pod:payments/payments-api-7d9f-qq4c', 'pod:payments/ledger-worker-5c8b-cd34', 'pod:platform/metrics-server-6d4c-77tq', 'node:ip-10-40-17-88', 'subnet:subnet-0d2b'],
        impact: 'The node hosts 3 traced pods and has already hit its memory eviction threshold.',
        next: 'Cordon and drain it to rebalance, or add capacity in us-east-1b.',
        cmds: ['kubectl top node ip-10-40-17-88', 'kubectl describe node ip-10-40-17-88'] },
      { id: 'cert', sev: 'warn', ns: null, root: 'cert:*.goldfish.dev',
        title: 'ACM *.goldfish.dev expires in 12 days · renewal pending validation',
        path: ['cert:*.goldfish.dev', 'alb:k8s-prodpublic-9c1a4e', 'dns:api.goldfish.dev', 'dns:shop.goldfish.dev'],
        impact: 'HTTPS:443 on k8s-prodpublic-9c1a4e serves api.goldfish.dev and shop.goldfish.dev with this certificate.',
        next: 'Restore the DNS validation CNAME in the goldfish.dev hosted zone so ACM can renew.',
        cmds: ['aws acm describe-certificate --certificate-arn arn:aws:acm:us-east-1:482100009017:certificate/7f3e --query Certificate.RenewalSummary'] },
      { id: 'ips', sev: 'warn', ns: null, root: 'subnet:subnet-0d2b',
        title: 'subnet-0d2b (us-east-1b) has 18 free IPs',
        path: ['node:ip-10-40-17-88', 'subnet:subnet-0d2b', 'vpc:vpc-0a71'],
        impact: 'The VPC CNI cannot place new pods in us-east-1b once these IPs run out.',
        next: 'Enable prefix delegation or add a secondary CIDR to vpc-0a71.',
        cmds: ['aws ec2 describe-subnets --subnet-ids subnet-0d2b --query "Subnets[].AvailableIpAddressCount"'] },
    ],
  };

  const stage = {
    id: 'stage-euw1', name: 'stage-euw1', provider: 'EKS', version: '1.29', region: 'eu-west-1', account: '7310·····2284',
    context: 'arn:aws:eks:eu-west-1:731000002284:cluster/stage-euw1', server: 'https://4D2E…91.yl4.eu-west-1.eks.amazonaws.com',
    source: '~/.kube/config', auth: 'exec · aws eks get-token --profile stage',
    usage: { cpu: 34, mem: 49, pods: 12, ips: 37 },
    vpc: { id: 'vpc-0e55', cidr: '10.60.0.0/16' },
    subnets: [
      { id: 'subnet-0f10', cidr: '10.60.8.0/22', az: 'eu-west-1a', free: 702, total: 1019 },
      { id: 'subnet-0f11', cidr: '10.60.12.0/22', az: 'eu-west-1b', free: 688, total: 1019 },
    ],
    sgs: [{ id: 'sg-0s1a', name: 'k8s-stagepublic', rules: 'in 443 from 0.0.0.0/0', used: 'ALB k8s-stagepublic-77d0b2' }],
    nodes: [
      { n: 'ip-10-60-9-14', az: 'eu-west-1a', subnet: 'subnet-0f10', type: 't3.large', cpu: 36, mem: 51, pods: 11, cap: 35, age: '9d' },
      { n: 'ip-10-60-13-201', az: 'eu-west-1b', subnet: 'subnet-0f11', type: 't3.large', cpu: 31, mem: 47, pods: 9, cap: 35, age: '9d' },
    ],
    albs: [{ n: 'k8s-stagepublic-77d0b2', scheme: 'internet-facing', type: 'application', dns: 'k8s-stagepublic-77d0b2-402.eu-west-1.elb.amazonaws.com',
      listeners: 'HTTPS:443', cert: '*.stage.goldfish.dev', waf: '—', sg: 'sg-0s1a', azs: 'a · b', group: 'stage-public' }],
    certs: [{ d: '*.stage.goldfish.dev', days: 74, status: 'ISSUED', renewal: 'ELIGIBLE', arn: 'arn:aws:acm:eu-west-1:731000002284:certificate/c11d…', used: 'k8s-stagepublic-77d0b2' }],
    wafs: [],
    dns: [{ n: 'api.stage.goldfish.dev', type: 'A · alias', zone: 'stage.goldfish.dev', alb: 'k8s-stagepublic-77d0b2' }],
    ns: [
      { n: 'payments', age: '140d', wl: [
        { k: 'Deployment', n: 'payments-api', img: 'ghcr.io/goldfish/payments-api:2.15.0-rc1', rep: 2, age: '1d', strat: 'RollingUpdate 25%', lim: { cpu: '500m', mem: '1Gi' },
          pods: [
            { n: 'payments-api-91ab-r2d2', node: 'ip-10-60-9-14', st: 'Running', cpu: 120, mem: 640, rs: 0, age: '1d' },
            { n: 'payments-api-91ab-c3po', node: 'ip-10-60-13-201', st: 'Running', cpu: 131, mem: 655, rs: 0, age: '1d' },
          ],
          svc: { n: 'payments-api', type: 'ClusterIP', ip: '172.20.9.40', port: 80, tp: 8080 },
          hpa: { min: 1, max: 4, cur: 2, m: 'cpu', v: 38, t: 70 }, cm: [{ n: 'payments-config', keys: 6 }], sec: [{ n: 'payments-db', type: 'Opaque', keys: 3 }] },
      ] },
      { n: 'platform', age: '140d', wl: [
        { k: 'Deployment', n: 'aws-load-balancer-controller', img: 'public.ecr.aws/eks/aws-load-balancer-controller:v2.8.1', rep: 1, age: '30d', strat: 'RollingUpdate 25%', lim: { cpu: '200m', mem: '512Mi' },
          pods: [{ n: 'aws-load-balancer-controller-4f1e-z9y8', node: 'ip-10-60-9-14', st: 'Running', cpu: 12, mem: 90, rs: 0, age: '30d' }],
          svc: { n: 'aws-load-balancer-webhook-service', type: 'ClusterIP', ip: '172.20.0.91', port: 443, tp: 9443 } },
      ] },
    ],
    ing: [{ ns: 'payments', n: 'payments', host: 'api.stage.goldfish.dev', alb: 'k8s-stagepublic-77d0b2',
      paths: [{ p: '/pay/*', svc: 'payments-api', port: 80, prio: 1, tg: { n: 'k8s-payments-paymenta-0c9d11', ok: 2, tot: 2, type: 'ip', port: 8080 } }] }],
    events: [{ t: '31m', type: 'Normal', reason: 'SuccessfullyReconciled', obj: 'ingress/payments', ns: 'payments', msg: 'Successfully reconciled', id: 'ing:payments/payments' }],
    issues: [],
  };

  const dev = {
    id: 'kind-dev', name: 'kind-dev', provider: 'kind', version: '1.31', region: 'local', account: '—',
    context: 'kind-dev', server: 'https://127.0.0.1:52144', source: '~/.kube/kind-dev.yaml', auth: 'client certificate (kind)',
    usage: { cpu: 18, mem: 42, pods: 13, ips: 0 },
    vpc: null, subnets: [], sgs: [],
    nodes: [{ n: 'kind-control-plane', az: '—', subnet: null, type: 'docker', cpu: 18, mem: 42, pods: 14, cap: 110, age: '2d' }],
    albs: [], certs: [], wafs: [], dns: [],
    ns: [{ n: 'payments', age: '2d', wl: [
      { k: 'Deployment', n: 'payments-api', img: 'payments-api:dev', rep: 1, age: '2h', strat: 'Recreate', lim: { cpu: '500m', mem: '1Gi' },
        pods: [{ n: 'payments-api-5f5f-dev1', node: 'kind-control-plane', st: 'Running', cpu: 60, mem: 410, rs: 0, age: '2h' }],
        svc: { n: 'payments-api', type: 'ClusterIP', ip: '10.96.14.2', port: 80, tp: 8080 } },
    ] }],
    ing: [], events: [], issues: [],
  };

  GF.clusters = [prod, stage, dev];
  GF.byCluster = (id) => GF.clusters.find((c) => c.id === id) || GF.clusters[0];

  // Clusters discovered by the Add Cluster flow. Only file paths and context names are kept.
  GF.discover = {
    scan: { label: 'Scanned ~/.kube/config and $KUBECONFIG', contexts: [
      { ctx: 'prod-use1', server: 'https://9C1A…F3.gr7.us-east-1.eks.amazonaws.com', auth: 'exec · aws eks get-token', file: '~/.kube/config', exists: 'same' },
      { ctx: 'stage-euw1', server: 'https://4D2E…91.yl4.eu-west-1.eks.amazonaws.com', auth: 'exec · aws eks get-token', file: '~/.kube/config', exists: 'same' },
      { ctx: 'qa-aps1', server: 'https://77AE…0C.sk1.ap-south-1.eks.amazonaws.com', auth: 'exec · aws eks get-token', file: '~/.kube/qa.yaml', region: 'ap-south-1' },
    ] },
    file: { label: 'Picked ~/Downloads/analytics-kubeconfig.yaml', contexts: [
      { ctx: 'analytics-use2', server: 'https://B310…7A.gr7.us-east-2.eks.amazonaws.com', auth: 'exec · aws eks get-token', file: '~/Downloads/analytics-kubeconfig.yaml', region: 'us-east-2' },
      { ctx: 'prod-use1', server: 'https://E0F1…22.gr7.us-east-2.eks.amazonaws.com', auth: 'exec · aws eks get-token', file: '~/Downloads/analytics-kubeconfig.yaml', exists: 'conflict', region: 'us-east-2' },
    ] },
    eks: { label: 'aws eks list-clusters (profiles prod, analytics)', contexts: [
      { ctx: 'prod-use1', server: 'arn:aws:eks:us-east-1:482100009017:cluster/prod-use1', auth: 'exec · aws eks get-token', file: 'generated in memory', exists: 'same' },
      { ctx: 'qa-aps1', server: 'arn:aws:eks:ap-south-1:482100009017:cluster/qa-aps1', auth: 'exec · aws eks get-token', file: 'generated in memory', region: 'ap-south-1' },
      { ctx: 'analytics-use2', server: 'arn:aws:eks:us-east-2:913300004410:cluster/analytics-use2', auth: 'exec · aws eks get-token', file: 'generated in memory', region: 'us-east-2' },
    ] },
  };

  GF.makeLite = function (ctx, opts) {
    const r = opts.region || 'local';
    const nodeName = 'ip-10-80-1-' + (10 + GF.clusters.length);
    return {
      id: opts.id || ctx.ctx, name: opts.name || ctx.ctx, provider: r === 'local' ? 'kind' : 'EKS', version: '1.30', region: r, account: '—',
      context: ctx.ctx, server: ctx.server, source: ctx.file, auth: ctx.auth, usage: { cpu: 22, mem: 35, pods: 8, ips: 12 },
      vpc: { id: 'vpc-0' + (GF.clusters.length + 3) + 'f', cidr: '10.80.0.0/16' },
      subnets: [{ id: 'subnet-0' + (GF.clusters.length + 3) + 'aa', cidr: '10.80.0.0/20', az: r + 'a', free: 3900, total: 4091 }], sgs: [],
      nodes: [{ n: nodeName, az: r + 'a', subnet: 'subnet-0' + (GF.clusters.length + 3) + 'aa', type: 'm7g.large', cpu: 22, mem: 35, pods: 8, cap: 29, age: '1h' }],
      albs: [], certs: [], wafs: [], dns: [],
      ns: [{ n: 'default', age: '1h', wl: [{ k: 'Deployment', n: 'hello', img: 'nginx:1.27', rep: 1, age: '1h', strat: 'RollingUpdate 25%', lim: { cpu: '100m', mem: '128Mi' },
        pods: [{ n: 'hello-6b7c-aa01', node: nodeName, st: 'Running', cpu: 2, mem: 12, rs: 0, age: '1h' }], svc: { n: 'hello', type: 'ClusterIP', ip: '172.20.1.10', port: 80, tp: 80 } }] }],
      ing: [], events: [], issues: [], added: true,
    };
  };
})();
