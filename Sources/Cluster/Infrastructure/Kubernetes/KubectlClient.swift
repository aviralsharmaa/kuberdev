import Foundation

protocol KubernetesProviding: Sendable {
  func toolPath() async -> String?
  func contexts() async throws -> [ClusterContext]
  func clusterData(context: String) async -> ClusterData
}

final class KubectlClient: KubernetesProviding, @unchecked Sendable {
  private let runner: ProcessRunner

  init(runner: ProcessRunner = ProcessRunner()) {
    self.runner = runner
  }

  func toolPath() async -> String? {
    runner.executablePath(for: "kubectl", refresh: true)
  }

  func contexts() async throws -> [ClusterContext] {
    let result = try await runner.run(
      tool: "kubectl",
      arguments: ["config", "view", "-o", "json"],
      timeout: 15
    )
    return try Self.decodeContexts(result.stdout)
  }

  func clusterData(context: String) async -> ClusterData {
    async let version = command(
      context: context,
      arguments: ["get", "--raw", "/version"],
      label: "Kubernetes version"
    )
    async let nodes = command(
      context: context,
      arguments: ["get", "nodes", "-o", "json"],
      label: "Nodes"
    )
    async let pods = command(
      context: context,
      arguments: ["get", "pods", "--all-namespaces", "-o", "json"],
      label: "Pods"
    )
    async let namespaces = command(
      context: context,
      arguments: ["get", "namespaces", "-o", "json"],
      label: "Namespaces"
    )
    async let workloads = command(
      context: context,
      arguments: [
        "get", "deployments,statefulsets,daemonsets,replicasets,jobs,cronjobs", "--all-namespaces",
        "-o", "json",
      ],
      label: "Workloads"
    )
    async let network = command(
      context: context,
      arguments: ["get", "services,ingresses", "--all-namespaces", "-o", "json"],
      label: "Network resources"
    )
    async let configMaps = command(
      context: context,
      arguments: [
        "get", "configmaps", "--all-namespaces", "-o",
        "custom-columns=NAMESPACE:.metadata.namespace,NAME:.metadata.name,CREATED:.metadata.creationTimestamp",
        "--no-headers",
      ],
      label: "ConfigMaps"
    )
    async let secrets = command(
      context: context,
      arguments: [
        "get", "secrets", "--all-namespaces", "--chunk-size=100", "-o",
        "custom-columns=NAMESPACE:.metadata.namespace,NAME:.metadata.name,TYPE:.type,CREATED:.metadata.creationTimestamp",
        "--no-headers",
      ],
      label: "Secrets metadata",
      requestTimeout: "60s",
      processTimeout: 90
    )
    async let warnings = command(
      context: context,
      arguments: [
        "get", "events", "--all-namespaces", "--field-selector", "type=Warning", "-o",
        "json",
      ],
      label: "Warning events"
    )
    async let topPods = command(
      context: context,
      arguments: ["top", "pods", "--all-namespaces", "--no-headers"],
      label: "Pod resource metrics"
    )
    async let topNodes = command(
      context: context,
      arguments: ["top", "nodes", "--no-headers"],
      label: "Node resource metrics"
    )

    let responses = await (
      version: version,
      nodes: nodes,
      pods: pods,
      namespaces: namespaces,
      workloads: workloads,
      network: network,
      configMaps: configMaps,
      secrets: secrets,
      warnings: warnings,
      topPods: topPods,
      topNodes: topNodes
    )
    return Self.buildClusterData(
      version: responses.version,
      nodes: responses.nodes,
      pods: responses.pods,
      namespaces: responses.namespaces,
      workloads: responses.workloads,
      network: responses.network,
      configMaps: responses.configMaps,
      secrets: responses.secrets,
      warnings: responses.warnings,
      topPods: responses.topPods,
      topNodes: responses.topNodes
    )
  }

  private func command(
    context: String,
    arguments: [String],
    label: String,
    requestTimeout: String = "15s",
    processTimeout: TimeInterval = 25
  ) async -> CommandPayload {
    do {
      let result = try await runner.run(
        tool: "kubectl",
        arguments: ["--context", context, "--request-timeout=\(requestTimeout)"] + arguments,
        timeout: processTimeout
      )
      return CommandPayload(label: label, data: result.stdout, error: nil)
    } catch {
      return CommandPayload(label: label, data: nil, error: error.localizedDescription)
    }
  }

  static func decodeContexts(_ data: Data) throws -> [ClusterContext] {
    let config = try JSONDecoder().decode(KubeconfigView.self, from: data)
    let servers = Dictionary(
      uniqueKeysWithValues: config.clusters.map { ($0.name, $0.cluster.server) })
    return config.contexts
      .map { item in
        ClusterContext(
          name: item.name,
          clusterName: item.context.cluster,
          userName: item.context.user,
          namespace: item.context.namespace,
          server: servers[item.context.cluster] ?? nil,
          isCurrent: item.name == config.currentContext
        )
      }
      .sorted {
        if $0.isCurrent != $1.isCurrent { return $0.isCurrent }
        return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
      }
  }

  static func buildClusterData(
    version: CommandPayload,
    nodes: CommandPayload,
    pods: CommandPayload,
    namespaces: CommandPayload,
    workloads: CommandPayload,
    network: CommandPayload,
    configMaps: CommandPayload = CommandPayload(label: "ConfigMaps", data: Data(), error: nil),
    secrets: CommandPayload = CommandPayload(label: "Secrets metadata", data: Data(), error: nil),
    warnings: CommandPayload,
    topPods: CommandPayload = CommandPayload(
      label: "Pod resource metrics", data: Data(), error: nil),
    topNodes: CommandPayload = CommandPayload(
      label: "Node resource metrics", data: Data(), error: nil)
  ) -> ClusterData {
    let decoder = JSONDecoder()
    var issues = [
      version, nodes, pods, namespaces, workloads, network, configMaps, secrets, warnings,
    ]
    .compactMap { payload in payload.error.map { "\(payload.label): \($0)" } }

    let versionInfo = decode(KubernetesVersionInfo.self, from: version.data, using: decoder)
    let nodeItems =
      decode(KubernetesList<KubernetesNode>.self, from: nodes.data, using: decoder)?.items ?? []
    let podItems =
      decode(KubernetesList<KubernetesPod>.self, from: pods.data, using: decoder)?.items ?? []
    let namespaceItems =
      decode(
        KubernetesList<KubernetesNamespace>.self,
        from: namespaces.data,
        using: decoder
      )?.items ?? []
    let workloadItems =
      decode(
        KubernetesList<KubernetesWorkload>.self,
        from: workloads.data,
        using: decoder
      )?.items ?? []
    let networkItems =
      decode(
        KubernetesList<KubernetesNetworkResource>.self,
        from: network.data,
        using: decoder
      )?.items ?? []
    let warningItems =
      decode(
        KubernetesList<KubernetesEvent>.self,
        from: warnings.data,
        using: decoder
      )?.items ?? []
    let configMapItems = parseConfigMaps(configMaps.data)
    let secretItems = parseSecrets(secrets.data)

    for (label, payload, decoded) in [
      (version.label, version.data, versionInfo != nil),
      (nodes.label, nodes.data, nodes.data == nil || !nodeItems.isEmpty || isEmptyList(nodes.data)),
      (pods.label, pods.data, pods.data == nil || !podItems.isEmpty || isEmptyList(pods.data)),
      (
        namespaces.label,
        namespaces.data,
        namespaces.data == nil || !namespaceItems.isEmpty || isEmptyList(namespaces.data)
      ),
      (
        workloads.label,
        workloads.data,
        workloads.data == nil || !workloadItems.isEmpty || isEmptyList(workloads.data)
      ),
      (
        network.label,
        network.data,
        network.data == nil || !networkItems.isEmpty || isEmptyList(network.data)
      ),
      (
        configMaps.label,
        configMaps.data,
        configMaps.data == nil || configMaps.data?.isEmpty == true || !configMapItems.isEmpty
      ),
      (
        secrets.label,
        secrets.data,
        secrets.data == nil || secrets.data?.isEmpty == true || !secretItems.isEmpty
      ),
      (
        warnings.label,
        warnings.data,
        warnings.data == nil || !warningItems.isEmpty || isEmptyList(warnings.data)
      ),
    ] where payload != nil && !decoded {
      issues.append("\(label): Cluster could not decode the kubectl response.")
    }

    let readyNodes = nodeItems.filter { node in
      node.status?.conditions?.contains { $0.type == "Ready" && $0.status == "True" } == true
    }.count
    let runningPods = podItems.filter { $0.status?.phase == "Running" }.count

    let nodeSummaries = nodeItems.map { item in
      NodeSummary(
        id: item.metadata.uid ?? item.metadata.name,
        name: item.metadata.name,
        ready: item.status?.conditions?.contains { $0.type == "Ready" && $0.status == "True" }
          == true,
        kubeletVersion: item.status?.nodeInfo?.kubeletVersion ?? "—",
        osImage: item.status?.nodeInfo?.osImage ?? "—",
        architecture: item.status?.nodeInfo?.architecture ?? "—",
        providerID: item.spec?.providerID ?? "—",
        internalIP: item.status?.addresses?.first(where: { $0.type == "InternalIP" })?.address
          ?? "—",
        createdAt: parseKubernetesDate(item.metadata.creationTimestamp)
      )
    }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }

    let podSummaries = podItems.map { item in
      let statuses = item.status?.containerStatuses ?? []
      let containers = item.spec?.containers ?? []
      let namespace = item.metadata.namespace ?? "default"
      let owner = item.metadata.ownerReferences?.first
      let labels = item.metadata.labels ?? [:]
      let services = networkItems.compactMap { resource -> String? in
        guard resource.kind == "Service",
          (resource.metadata.namespace ?? "default") == namespace,
          let selector = resource.spec?.selector,
          !selector.isEmpty,
          selector.allSatisfy({ labels[$0.key] == $0.value })
        else { return nil }
        return resource.metadata.name
      }
      let oomKilled = statuses.compactMap { status -> String? in
        let reason = status.lastState?.terminated?.reason ?? status.state?.terminated?.reason
        return reason == "OOMKilled" ? status.name : nil
      }
      return PodSummary(
        id: item.metadata.uid ?? "\(namespace)/\(item.metadata.name)",
        namespace: namespace,
        name: item.metadata.name,
        phase: item.status?.phase ?? "Unknown",
        nodeName: item.spec?.nodeName ?? "—",
        podIP: item.status?.podIP ?? "—",
        ownerKind: owner?.kind ?? "Unmanaged",
        ownerName: owner?.name ?? "—",
        services: services.sorted(),
        containers: containers.count > 0 ? containers.count : statuses.count,
        readyContainers: statuses.filter(\.ready).count,
        restarts: statuses.reduce(0) { $0 + $1.restartCount },
        oomKilledContainers: oomKilled,
        cpuRequestMillicores: containers.reduce(0) {
          $0 + cpuMillicores($1.resources?.requests?["cpu"])
        },
        cpuLimitMillicores: containers.reduce(0) {
          $0 + cpuMillicores($1.resources?.limits?["cpu"])
        },
        memoryRequestBytes: containers.reduce(0) {
          $0 + memoryBytes($1.resources?.requests?["memory"])
        },
        memoryLimitBytes: containers.reduce(0) {
          $0 + memoryBytes($1.resources?.limits?["memory"])
        },
        createdAt: parseKubernetesDate(item.metadata.creationTimestamp)
      )
    }.sorted { lhs, rhs in
      if lhs.namespace != rhs.namespace { return lhs.namespace < rhs.namespace }
      return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
    }

    let namespaceSummaries = namespaceItems.map { item in
      NamespaceSummary(
        id: item.metadata.uid ?? item.metadata.name,
        name: item.metadata.name,
        phase: item.status?.phase ?? "Active",
        createdAt: parseKubernetesDate(item.metadata.creationTimestamp)
      )
    }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }

    let workloadSummaries = workloadItems.map { item in
      let desired = item.desired
      let ready = item.ready
      let status: String
      switch item.kind {
      case "Job":
        if (item.status?.failed ?? 0) > 0 {
          status = "Failed"
        } else if ready >= desired {
          status = "Complete"
        } else {
          status = "Running"
        }
      case "CronJob":
        if item.spec?.suspend == true {
          status = "Suspended"
        } else if (item.status?.active ?? 0) > 0 {
          status = "Running"
        } else {
          status = "Scheduled"
        }
      default:
        if desired == 0 {
          status = "Idle"
        } else if ready >= desired {
          status = "Healthy"
        } else {
          status = "Degraded"
        }
      }
      let namespace = item.metadata.namespace ?? "default"
      return WorkloadSummary(
        id: "\(namespace)/\(item.kind ?? "Workload")/\(item.metadata.name)",
        kind: item.kind ?? "Workload",
        namespace: namespace,
        name: item.metadata.name,
        ready: ready,
        desired: desired,
        status: status
      )
    }.sorted { lhs, rhs in
      if lhs.namespace != rhs.namespace { return lhs.namespace < rhs.namespace }
      return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
    }

    let networkSummaries = networkItems.map(Self.networkSummary)
      .sorted { lhs, rhs in
        if lhs.namespace != rhs.namespace { return lhs.namespace < rhs.namespace }
        return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
      }

    let metrics = buildResourceMetrics(
      podData: topPods.data,
      nodeData: topNodes.data,
      pods: podSummaries,
      issue: [topPods.error, topNodes.error].compactMap { $0 }.first
    )

    let snapshot = ClusterSnapshot(
      kubernetesVersion: versionInfo?.gitVersion ?? "Unavailable",
      readyNodes: readyNodes,
      totalNodes: nodeItems.count,
      runningPods: runningPods,
      totalPods: podItems.count,
      namespaces: namespaceItems.count,
      workloads: workloadItems.count,
      warningEvents: warningItems.count,
      updatedAt: .now
    )
    return ClusterData(
      snapshot: snapshot,
      nodes: nodeSummaries,
      pods: podSummaries,
      workloads: workloadSummaries,
      namespaces: namespaceSummaries,
      networkResources: networkSummaries,
      configMaps: configMapItems,
      secrets: secretItems,
      metrics: metrics,
      issues: issues
    )
  }

  private static func networkSummary(_ item: KubernetesNetworkResource) -> NetworkResourceSummary {
    let kind = item.kind ?? "Network"
    let namespace = item.metadata.namespace ?? "default"
    let addresses = item.status?.loadBalancer?.ingress ?? []
    let loadBalancerAddress = addresses.compactMap { $0.hostname ?? $0.ip }.first
    let hosts = item.spec?.rules?.compactMap(\.host) ?? []
    let endpoint = loadBalancerAddress ?? hosts.first ?? item.spec?.clusterIP ?? "—"
    let exposure = kind == "Ingress" ? "Ingress" : item.spec?.type ?? "Service"
    let ports =
      item.spec?.ports?.compactMap { port -> String? in
        guard let number = port.port else { return nil }
        let protocolName = port.protocolName ?? "TCP"
        return "\(number)/\(protocolName)"
      }.joined(separator: ", ") ?? ""
    return NetworkResourceSummary(
      id: "\(namespace)/\(kind)/\(item.metadata.name)",
      kind: kind,
      namespace: namespace,
      name: item.metadata.name,
      exposure: exposure,
      endpoint: endpoint,
      ports: ports.isEmpty ? (kind == "Ingress" ? "HTTP/S" : "—") : ports,
      portNumbers: item.spec?.ports?.compactMap(\.port) ?? []
    )
  }

  private static func buildResourceMetrics(
    podData: Data?,
    nodeData: Data?,
    pods: [PodSummary],
    issue: String?
  ) -> ClusterResourceMetrics {
    let podMetrics: [PodResourceMetric] = String(decoding: podData ?? Data(), as: UTF8.self)
      .split(whereSeparator: \.isNewline)
      .compactMap { line in
        let fields = line.split(whereSeparator: \.isWhitespace).map(String.init)
        guard fields.count >= 4 else { return nil }
        let namespace = fields[0]
        let name = fields[1]
        let cpu = cpuMillicores(fields[2])
        let memory = memoryBytes(fields[3])
        let pod = pods.first { $0.namespace == namespace && $0.name == name }
        return PodResourceMetric(
          namespace: namespace,
          name: name,
          cpuMillicores: cpu,
          memoryBytes: memory,
          cpuPercentOfLimit: percentage(used: cpu, limit: pod?.cpuLimitMillicores ?? 0),
          memoryPercentOfLimit: percentage(used: memory, limit: pod?.memoryLimitBytes ?? 0)
        )
      }

    let nodeMetrics: [NodeResourceMetric] = String(decoding: nodeData ?? Data(), as: UTF8.self)
      .split(whereSeparator: \.isNewline)
      .compactMap { line in
        let fields = line.split(whereSeparator: \.isWhitespace).map(String.init)
        guard fields.count >= 5 else { return nil }
        return NodeResourceMetric(
          name: fields[0],
          cpuMillicores: cpuMillicores(fields[1]),
          cpuPercent: percent(fields[2]),
          memoryBytes: memoryBytes(fields[3]),
          memoryPercent: percent(fields[4])
        )
      }

    var alerts: [ResourceAlert] = []
    for metric in podMetrics {
      if let value = metric.cpuPercentOfLimit, value >= 75 {
        alerts.append(
          ResourceAlert(
            id: "pod-cpu/\(metric.id)", severity: value >= 90 ? .critical : .warning,
            namespace: metric.namespace, resource: metric.name,
            message: "CPU uses \(Int(value.rounded()))% of its configured limit.",
            utilizationPercent: value
          ))
      }
      if let value = metric.memoryPercentOfLimit, value >= 75 {
        alerts.append(
          ResourceAlert(
            id: "pod-memory/\(metric.id)", severity: value >= 90 ? .critical : .warning,
            namespace: metric.namespace, resource: metric.name,
            message: "Memory uses \(Int(value.rounded()))% of its configured limit.",
            utilizationPercent: value
          ))
      }
    }
    for pod in pods {
      if !pod.oomKilledContainers.isEmpty {
        alerts.append(
          ResourceAlert(
            id: "oom/\(pod.id)", severity: .critical, namespace: pod.namespace,
            resource: pod.name,
            message: "OOMKilled: \(pod.oomKilledContainers.joined(separator: ", ")).",
            utilizationPercent: 100
          ))
      } else if pod.restarts >= 5 {
        alerts.append(
          ResourceAlert(
            id: "restarts/\(pod.id)", severity: .warning, namespace: pod.namespace,
            resource: pod.name, message: "Pod has restarted \(pod.restarts) times.",
            utilizationPercent: 75
          ))
      }
    }
    for node in nodeMetrics {
      if node.cpuPercent >= 75 {
        alerts.append(
          ResourceAlert(
            id: "node-cpu/\(node.id)", severity: node.cpuPercent >= 90 ? .critical : .warning,
            namespace: "cluster", resource: node.name,
            message: "Node CPU usage is \(Int(node.cpuPercent.rounded()))%.",
            utilizationPercent: node.cpuPercent
          ))
      }
      if node.memoryPercent >= 75 {
        alerts.append(
          ResourceAlert(
            id: "node-memory/\(node.id)", severity: node.memoryPercent >= 90 ? .critical : .warning,
            namespace: "cluster", resource: node.name,
            message: "Node memory usage is \(Int(node.memoryPercent.rounded()))%.",
            utilizationPercent: node.memoryPercent
          ))
      }
    }

    return ClusterResourceMetrics(
      pods: podMetrics,
      nodes: nodeMetrics,
      alerts: alerts.sorted { $0.severity.rawValue < $1.severity.rawValue },
      issue: issue
    )
  }

  private static func percentage(used: Double, limit: Double) -> Double? {
    guard limit > 0 else { return nil }
    return used / limit * 100
  }

  private static func percent(_ value: String) -> Double {
    Double(value.trimmingCharacters(in: CharacterSet(charactersIn: "%"))) ?? 0
  }

  private static func cpuMillicores(_ value: String?) -> Double {
    guard let value, !value.isEmpty else { return 0 }
    if value.hasSuffix("n") { return (Double(value.dropLast()) ?? 0) / 1_000_000 }
    if value.hasSuffix("u") { return (Double(value.dropLast()) ?? 0) / 1_000 }
    if value.hasSuffix("m") { return Double(value.dropLast()) ?? 0 }
    return (Double(value) ?? 0) * 1_000
  }

  private static func memoryBytes(_ value: String?) -> Double {
    guard let value, !value.isEmpty else { return 0 }
    let units: [(String, Double)] = [
      ("Ei", pow(1024, 6)), ("Pi", pow(1024, 5)), ("Ti", pow(1024, 4)),
      ("Gi", pow(1024, 3)), ("Mi", pow(1024, 2)), ("Ki", 1024),
      ("G", 1_000_000_000), ("M", 1_000_000), ("K", 1_000),
    ]
    for (suffix, multiplier) in units where value.hasSuffix(suffix) {
      return (Double(value.dropLast(suffix.count)) ?? 0) * multiplier
    }
    return Double(value) ?? 0
  }

  private static func parseConfigMaps(_ data: Data?) -> [ConfigMapSummary] {
    guard let data else { return [] }
    return String(decoding: data, as: UTF8.self)
      .split(whereSeparator: \.isNewline)
      .compactMap { line in
        let fields = line.split(whereSeparator: \.isWhitespace).map(String.init)
        guard fields.count >= 2 else { return nil }
        let namespace = fields[0]
        let name = fields[1]
        return ConfigMapSummary(
          id: "\(namespace)/ConfigMap/\(name)",
          namespace: namespace,
          name: name,
          createdAt: fields.count > 2 ? parseKubernetesDate(fields[2]) : nil
        )
      }
      .sorted { lhs, rhs in
        if lhs.namespace != rhs.namespace { return lhs.namespace < rhs.namespace }
        return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
      }
  }

  private static func parseSecrets(_ data: Data?) -> [SecretSummary] {
    guard let data else { return [] }
    return String(decoding: data, as: UTF8.self)
      .split(whereSeparator: \.isNewline)
      .compactMap { line in
        let fields = line.split(whereSeparator: \.isWhitespace).map(String.init)
        guard fields.count >= 3 else { return nil }
        let namespace = fields[0]
        let name = fields[1]
        return SecretSummary(
          id: "\(namespace)/Secret/\(name)",
          namespace: namespace,
          name: name,
          type: fields[2],
          createdAt: fields.count > 3 ? parseKubernetesDate(fields[3]) : nil
        )
      }
      .sorted { lhs, rhs in
        if lhs.namespace != rhs.namespace { return lhs.namespace < rhs.namespace }
        return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
      }
  }

  private static func parseKubernetesDate(_ value: String?) -> Date? {
    guard let value, value != "<none>" else { return nil }
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    if let date = formatter.date(from: value) { return date }
    formatter.formatOptions = [.withInternetDateTime]
    return formatter.date(from: value)
  }

  private static func decode<Value: Decodable>(
    _ type: Value.Type,
    from data: Data?,
    using decoder: JSONDecoder
  ) -> Value? {
    guard let data else { return nil }
    return try? decoder.decode(type, from: data)
  }

  private static func isEmptyList(_ data: Data?) -> Bool {
    guard let data,
      let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
      let items = object["items"] as? [Any]
    else { return false }
    return items.isEmpty
  }
}

struct CommandPayload: Sendable {
  let label: String
  let data: Data?
  let error: String?
}
