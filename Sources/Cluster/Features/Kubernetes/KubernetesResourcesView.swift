import SwiftUI

enum KubernetesResourceTab: String, CaseIterable, Identifiable {
  case pods
  case nodes
  case namespaces
  case network
  case configMaps
  case secrets
  case events
  case storage
  case autoscaling
  case workloads

  var id: String { rawValue }

  var title: String {
    switch self {
    case .workloads: "Workloads"
    case .pods: "Pods"
    case .nodes: "Nodes"
    case .namespaces: "Namespaces"
    case .network: "Network"
    case .configMaps: "ConfigMaps"
    case .secrets: "Secrets"
    case .events: "Events"
    case .storage: "Storage"
    case .autoscaling: "Autoscaling"
    }
  }

  var systemImage: String {
    switch self {
    case .workloads: "shippingbox"
    case .pods: "cube"
    case .nodes: "server.rack"
    case .namespaces: "folder"
    case .network: "network"
    case .configMaps: "doc.text"
    case .secrets: "key"
    case .events: "bell.badge"
    case .storage: "externaldrive"
    case .autoscaling: "arrow.up.and.down.and.arrow.left.and.right"
    }
  }
}

struct KubernetesResourcesView: View {
  @EnvironmentObject private var model: AppModel
  @State private var selectedTab: KubernetesResourceTab = .pods
  @State private var selectedNamespace = "All namespaces"
  @State private var searchText = ""
  @State private var selectedWorkloadID: String?
  @State private var selectedPodID: String?
  @State private var selectedNodeID: String?
  @State private var selectedNamespaceID: String?
  @State private var selectedNetworkID: String?
  @State private var selectedConfigMapID: String?
  @State private var selectedSecretID: String?
  @State private var selectedSupplementalID: String?
  @State private var supplemental = SupplementalKubernetesData.empty
  @State private var supplementalIssue: String?

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      header

      if model.isLoadingCluster && model.clusterData == nil {
        ProgressView("Loading Kubernetes resources…")
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else if let data = model.clusterData {
        tabPicker(data)
        HSplitView {
          table(for: data)
            .frame(minWidth: 600, maxWidth: .infinity, maxHeight: .infinity)
          if hasSelection(in: data) {
            ZStack(alignment: .topTrailing) {
              detail(for: data)
                .frame(minWidth: 280, idealWidth: 320, maxWidth: 380, maxHeight: .infinity)
              Button {
                clearSelection()
              } label: {
                Image(systemName: "xmark")
              }
              .buttonStyle(.plain)
              .padding(10)
              .help("Close resource details")
            }
          }
        }
        .clusterPanel(padding: 0)

      } else {
        ClusterEmptyState(
          title: "No cluster selected",
          message: "Choose a kubeconfig context to inspect Kubernetes resources.",
          systemImage: "cursorarrow.click"
        )
      }
    }
    .padding(ClusterTheme.contentPadding)
    .background(ClusterTheme.canvas)
    .task(id: model.selectedContextID) { await loadSupplementalResources() }
    .onChange(of: model.kubernetesResourceFocus, initial: true) { _, focus in
      guard let focus, let data = model.clusterData else { return }
      apply(focus: focus, data: data)
    }
  }

  private var header: some View {
    HStack(alignment: .bottom, spacing: 12) {
      SectionTitle(
        title: "Kubernetes resources",
        subtitle: "Operational context grouped by resource type"
      )
      Spacer()
      if namespaceFilterVisible, let data = model.clusterData {
        Picker("Namespace", selection: $selectedNamespace) {
          Text("All namespaces").tag("All namespaces")
          ForEach(data.namespaces.map(\.name), id: \.self) { Text($0).tag($0) }
        }
        .frame(width: 180)
      }
      TextField("Filter current tab", text: $searchText)
        .textFieldStyle(.roundedBorder)
        .frame(width: 220)
      Button {
        Task { await model.refreshCluster() }
      } label: {
        Label("Refresh", systemImage: "arrow.clockwise")
      }
      .buttonStyle(.bordered)
      .disabled(model.isLoadingCluster)
    }
  }

  private func tabPicker(_ data: ClusterData) -> some View {
    HStack(spacing: 10) {
      Picker("Resource type", selection: $selectedTab) {
        ForEach(KubernetesResourceTab.allCases) { tab in
          Text("\(tab.title)  \(count(for: tab, data: data))").tag(tab)
        }
      }
      .pickerStyle(.segmented)
      .labelsHidden()
    }
  }

  @ViewBuilder
  private func table(for data: ClusterData) -> some View {
    switch selectedTab {
    case .workloads:
      Table(filteredWorkloads(data.workloads), selection: $selectedWorkloadID) {
        TableColumn("Status") { item in
          StatusPill(label: item.status, color: workloadColor(item.status))
        }
        .width(95)
        TableColumn("Kind", value: \.kind).width(105)
        TableColumn("Namespace", value: \.namespace)
        TableColumn("Name", value: \.name)
        TableColumn("Ready") { item in Text(item.readyDisplay).monospacedDigit() }.width(70)
      }
    case .pods:
      Table(filteredPods(data.pods), selection: $selectedPodID) {
        TableColumn("Phase") { pod in
          StatusPill(
            label: pod.phase,
            color: pod.phase == "Running" ? ClusterTheme.success : ClusterTheme.warning)
        }
        .width(90)
        TableColumn("Namespace", value: \.namespace)
        TableColumn("Name", value: \.name)
        TableColumn("Owner") { pod in Text("\(pod.ownerKind)/\(pod.ownerName)") }
        TableColumn("Services") { pod in
          Text(pod.services.isEmpty ? "—" : pod.services.joined(separator: ", "))
        }
        TableColumn("Ready") { pod in Text(pod.readiness).monospacedDigit() }.width(65)
        TableColumn("Restarts") { pod in Text("\(pod.restarts)").monospacedDigit() }.width(70)
        TableColumn("CPU") { pod in
          Text(formatCPU(metric(for: pod, data: data)?.cpuMillicores ?? 0)).monospacedDigit()
        }.width(70)
        TableColumn("Memory") { pod in
          Text(formatBytes(metric(for: pod, data: data)?.memoryBytes ?? 0)).monospacedDigit()
        }.width(85)
        TableColumn("Issue") { pod in
          Text(
            pod.oomKilledContainers.isEmpty
              ? (pod.restarts > 0 ? "\(pod.restarts) restarts" : "—") : "OOMKilled"
          )
          .foregroundStyle(
            pod.oomKilledContainers.isEmpty ? ClusterTheme.secondaryText : ClusterTheme.danger)
        }.width(90)
      }
    case .nodes:
      Table(filteredNodes(data.nodes), selection: $selectedNodeID) {
        TableColumn("Ready") { node in
          Image(systemName: node.ready ? "checkmark.circle.fill" : "xmark.circle.fill")
            .foregroundStyle(node.ready ? ClusterTheme.success : ClusterTheme.danger)
        }
        .width(55)
        TableColumn("Name", value: \.name)
        TableColumn("Internal IP", value: \.internalIP)
        TableColumn("Kubelet", value: \.kubeletVersion)
        TableColumn("Architecture", value: \.architecture).width(100)
      }
    case .namespaces:
      Table(filteredNamespaces(data.namespaces), selection: $selectedNamespaceID) {
        TableColumn("Status") { namespace in
          StatusPill(
            label: namespace.phase,
            color: namespace.phase == "Active" ? ClusterTheme.success : ClusterTheme.warning
          )
        }
        .width(90)
        TableColumn("Name", value: \.name)
        TableColumn("Created") { namespace in dateText(namespace.createdAt) }.width(125)
      }
    case .network:
      Table(filteredNetwork(data.networkResources), selection: $selectedNetworkID) {
        TableColumn("Kind", value: \.kind).width(85)
        TableColumn("Namespace", value: \.namespace)
        TableColumn("Name", value: \.name)
        TableColumn("Exposure", value: \.exposure).width(105)
        TableColumn("Endpoint", value: \.endpoint)
        TableColumn("Ports", value: \.ports).width(95)
        TableColumn("Port-forward") { item in
          Text(portForwardCommand(item))
            .font(.system(size: 10.5, design: .monospaced))
            .textSelection(.enabled)
        }
      }
    case .configMaps:
      Table(filteredConfigMaps(data.configMaps), selection: $selectedConfigMapID) {
        TableColumn("Namespace", value: \.namespace)
        TableColumn("Name", value: \.name)
        TableColumn("Created") { item in dateText(item.createdAt) }.width(125)
      }
    case .secrets:
      Table(filteredSecrets(data.secrets), selection: $selectedSecretID) {
        TableColumn("Namespace", value: \.namespace)
        TableColumn("Name", value: \.name)
        TableColumn("Type", value: \.type)
        TableColumn("Created") { item in dateText(item.createdAt) }.width(125)
      }
    case .events, .storage, .autoscaling:
      Table(filteredSupplemental(resources(for: selectedTab)), selection: $selectedSupplementalID) {
        TableColumn("Kind", value: \.kind).width(105)
        TableColumn("Namespace", value: \.namespace)
        TableColumn("Name", value: \.name)
        TableColumn("Status", value: \.status).width(105)
        TableColumn("Context", value: \.detail)
      }
    }
  }

  @ViewBuilder
  private func detail(for data: ClusterData) -> some View {
    switch selectedTab {
    case .workloads:
      if let item = data.workloads.first(where: { $0.id == selectedWorkloadID }) {
        ResourceContextPanel(
          title: item.name,
          kind: item.kind,
          status: item.status,
          statusColor: workloadColor(item.status),
          rows: [
            ("Namespace", item.namespace),
            ("Ready", item.readyDisplay),
            ("Desired", "\(item.desired)"),
          ]
        )
      } else {
        selectionPrompt(.workloads)
      }
    case .pods:
      if let item = data.pods.first(where: { $0.id == selectedPodID }) {
        ResourceContextPanel(
          title: item.name,
          kind: "Pod",
          status: item.phase,
          statusColor: item.phase == "Running" ? ClusterTheme.success : ClusterTheme.warning,
          rows: [
            ("Namespace", item.namespace),
            ("Owner", "\(item.ownerKind)/\(item.ownerName)"),
            (
              "Services",
              item.services.isEmpty
                ? "No matching Service selector" : item.services.joined(separator: ", ")
            ),
            ("Ready", item.readiness),
            ("Restarts", "\(item.restarts)"),
            (
              "OOMKilled",
              item.oomKilledContainers.isEmpty
                ? "None" : item.oomKilledContainers.joined(separator: ", ")
            ),
            ("CPU usage", formatCPU(metric(for: item, data: data)?.cpuMillicores ?? 0)),
            (
              "CPU request / limit",
              "\(formatCPU(item.cpuRequestMillicores)) / \(formatCPU(item.cpuLimitMillicores))"
            ),
            ("Memory usage", formatBytes(metric(for: item, data: data)?.memoryBytes ?? 0)),
            (
              "Memory request / limit",
              "\(formatBytes(item.memoryRequestBytes)) / \(formatBytes(item.memoryLimitBytes))"
            ),
            ("Node", item.nodeName),
            ("Pod IP", item.podIP),
            ("Created", formattedDate(item.createdAt)),
          ]
        )
      } else {
        selectionPrompt(.pods)
      }
    case .nodes:
      if let item = data.nodes.first(where: { $0.id == selectedNodeID }) {
        ResourceContextPanel(
          title: item.name,
          kind: "Node",
          status: item.ready ? "Ready" : "Not Ready",
          statusColor: item.ready ? ClusterTheme.success : ClusterTheme.danger,
          rows: [
            (
              "What it does",
              "A Node is a worker machine. The scheduler places Pods here and kubelet keeps their containers running."
            ),
            ("Internal IP", item.internalIP),
            ("Architecture", item.architecture),
            ("Kubelet", item.kubeletVersion),
            ("OS", item.osImage),
            ("Provider ID", item.providerID),
            ("Created", formattedDate(item.createdAt)),
          ]
        )
      } else {
        selectionPrompt(.nodes)
      }
    case .namespaces:
      if let item = data.namespaces.first(where: { $0.id == selectedNamespaceID }) {
        ResourceContextPanel(
          title: item.name,
          kind: "Namespace",
          status: item.phase,
          statusColor: item.phase == "Active" ? ClusterTheme.success : ClusterTheme.warning,
          rows: [("Created", formattedDate(item.createdAt))]
        )
      } else {
        selectionPrompt(.namespaces)
      }
    case .network:
      if let item = data.networkResources.first(where: { $0.id == selectedNetworkID }) {
        ResourceContextPanel(
          title: item.name,
          kind: item.kind,
          status: item.exposure,
          statusColor: item.isExternal ? ClusterTheme.warning : ClusterTheme.secondaryText,
          rows: [
            ("Namespace", item.namespace),
            ("Endpoint", item.endpoint),
            ("Ports", item.ports),
            ("Port-forward command", portForwardCommand(item)),
            ("External", item.isExternal ? "Yes" : "No"),
          ]
        )
      } else {
        selectionPrompt(.network)
      }
    case .configMaps:
      if let item = data.configMaps.first(where: { $0.id == selectedConfigMapID }) {
        ResourceContextPanel(
          title: item.name,
          kind: "ConfigMap",
          status: "Metadata",
          statusColor: ClusterTheme.accent,
          rows: [
            ("Namespace", item.namespace),
            ("Created", formattedDate(item.createdAt)),
          ]
        )
      } else {
        selectionPrompt(.configMaps)
      }
    case .secrets:
      if let item = data.secrets.first(where: { $0.id == selectedSecretID }) {
        ResourceContextPanel(
          title: item.name,
          kind: "Secret",
          status: "Metadata only",
          statusColor: ClusterTheme.accent,
          rows: [
            ("Namespace", item.namespace),
            ("Type", item.type),
            ("Created", formattedDate(item.createdAt)),
            ("Values", "Never loaded by Cluster"),
          ]
        )
      } else {
        selectionPrompt(.secrets)
      }
    case .events, .storage, .autoscaling:
      if let item = resources(for: selectedTab).first(where: { $0.id == selectedSupplementalID }) {
        ResourceContextPanel(
          title: item.name,
          kind: item.kind,
          status: item.status,
          statusColor: item.status == "Warning" || item.status == "Failed"
            ? ClusterTheme.warning : ClusterTheme.accent,
          rows: [
            ("Namespace", item.namespace),
            ("Context", item.detail),
            ("Created", item.created),
          ]
        )
      } else {
        selectionPrompt(selectedTab)
      }
    }
  }

  private func hasSelection(in data: ClusterData) -> Bool {
    switch selectedTab {
    case .workloads: data.workloads.contains { $0.id == selectedWorkloadID }
    case .pods: data.pods.contains { $0.id == selectedPodID }
    case .nodes: data.nodes.contains { $0.id == selectedNodeID }
    case .namespaces: data.namespaces.contains { $0.id == selectedNamespaceID }
    case .network: data.networkResources.contains { $0.id == selectedNetworkID }
    case .configMaps: data.configMaps.contains { $0.id == selectedConfigMapID }
    case .secrets: data.secrets.contains { $0.id == selectedSecretID }
    case .events, .storage, .autoscaling:
      resources(for: selectedTab).contains { $0.id == selectedSupplementalID }
    }
  }

  private func clearSelection() {
    switch selectedTab {
    case .workloads: selectedWorkloadID = nil
    case .pods: selectedPodID = nil
    case .nodes: selectedNodeID = nil
    case .namespaces: selectedNamespaceID = nil
    case .network: selectedNetworkID = nil
    case .configMaps: selectedConfigMapID = nil
    case .secrets: selectedSecretID = nil
    case .events, .storage, .autoscaling: selectedSupplementalID = nil
    }
  }

  private func apply(focus: KubernetesResourceFocus, data: ClusterData) {
    if focus.tab == "nodes" {
      selectedTab = .nodes
      selectedNamespace = "All namespaces"
      selectedNodeID = data.nodes.first { $0.name == focus.resource }?.id
    } else {
      selectedTab = .pods
      selectedNamespace = focus.namespace
      selectedPodID =
        data.pods.first {
          $0.namespace == focus.namespace && $0.name == focus.resource
        }?.id
    }
    model.consumeKubernetesResourceFocus()
  }

  private func selectionPrompt(_ tab: KubernetesResourceTab) -> some View {
    ClusterEmptyState(
      title: "Select a \(tab.title.dropLast(tab == .network ? 0 : 1)) resource",
      message: "Click a row to see its operational context.",
      systemImage: tab.systemImage
    )
  }

  private func count(for tab: KubernetesResourceTab, data: ClusterData) -> Int {
    switch tab {
    case .workloads: data.workloads.count
    case .pods: data.pods.count
    case .nodes: data.nodes.count
    case .namespaces: data.namespaces.count
    case .network: data.networkResources.count
    case .configMaps: data.configMaps.count
    case .secrets: data.secrets.count
    case .events: supplemental.events.count
    case .storage: supplemental.storage.count
    case .autoscaling: supplemental.autoscaling.count
    }
  }

  private func matches(_ values: String...) -> Bool {
    let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    return query.isEmpty || values.contains { $0.localizedCaseInsensitiveContains(query) }
  }

  private var namespaceFilterVisible: Bool {
    switch selectedTab {
    case .pods, .network, .configMaps, .secrets, .events, .storage, .autoscaling, .workloads:
      true
    case .nodes, .namespaces:
      false
    }
  }

  private func namespaceMatches(_ namespace: String) -> Bool {
    selectedNamespace == "All namespaces" || namespace == selectedNamespace
  }

  private func filteredWorkloads(_ items: [WorkloadSummary]) -> [WorkloadSummary] {
    items.filter {
      namespaceMatches($0.namespace) && matches($0.name, $0.namespace, $0.kind, $0.status)
    }
  }

  private func filteredPods(_ items: [PodSummary]) -> [PodSummary] {
    items.filter {
      namespaceMatches($0.namespace) && matches($0.name, $0.namespace, $0.phase, $0.nodeName)
    }
  }

  private func filteredNodes(_ items: [NodeSummary]) -> [NodeSummary] {
    items.filter { matches($0.name, $0.internalIP, $0.kubeletVersion, $0.osImage) }
  }

  private func filteredNamespaces(_ items: [NamespaceSummary]) -> [NamespaceSummary] {
    items.filter { matches($0.name, $0.phase) }
  }

  private func filteredNetwork(_ items: [NetworkResourceSummary]) -> [NetworkResourceSummary] {
    items.filter {
      namespaceMatches($0.namespace) && matches($0.name, $0.namespace, $0.kind, $0.endpoint)
    }
  }

  private func filteredConfigMaps(_ items: [ConfigMapSummary]) -> [ConfigMapSummary] {
    items.filter { namespaceMatches($0.namespace) && matches($0.name, $0.namespace) }
  }

  private func filteredSecrets(_ items: [SecretSummary]) -> [SecretSummary] {
    items.filter { namespaceMatches($0.namespace) && matches($0.name, $0.namespace, $0.type) }
  }

  private func filteredSupplemental(_ items: [SupplementalKubernetesResource])
    -> [SupplementalKubernetesResource]
  {
    items.filter {
      namespaceMatches($0.namespace)
        && matches($0.name, $0.namespace, $0.kind, $0.status, $0.detail)
    }
  }

  private func resources(for tab: KubernetesResourceTab) -> [SupplementalKubernetesResource] {
    switch tab {
    case .events: supplemental.events
    case .storage: supplemental.storage
    case .autoscaling: supplemental.autoscaling
    default: []
    }
  }

  private func loadSupplementalResources() async {
    guard let context = model.selectedContextID else {
      supplemental = .empty
      return
    }
    let loader = SupplementalKubernetesLoader()
    let result = await loader.load(context: context)
    supplemental = result.data
    supplementalIssue = result.issue
  }

  private func portForwardCommand(_ item: NetworkResourceSummary) -> String {
    guard item.kind == "Service", let port = item.portNumbers.first,
      let context = model.selectedContextID
    else {
      return item.kind == "Service"
        ? "No Service port available" : "Port-forward the backing Service"
    }
    return
      "kubectl --context \(shellQuote(context)) -n \(shellQuote(item.namespace)) port-forward service/\(shellQuote(item.name)) \(port):\(port)"
  }

  private func shellQuote(_ value: String) -> String {
    "'\(value.replacingOccurrences(of: "'", with: "'\\''"))'"
  }

  private func metric(for pod: PodSummary, data: ClusterData) -> PodResourceMetric? {
    data.metrics.pods.first { $0.namespace == pod.namespace && $0.name == pod.name }
  }

  private func formatCPU(_ millicores: Double) -> String {
    guard millicores > 0 else { return "—" }
    return millicores >= 1_000
      ? String(format: "%.2f cores", millicores / 1_000)
      : String(format: "%.0f m", millicores)
  }

  private func formatBytes(_ bytes: Double) -> String {
    guard bytes > 0 else { return "—" }
    return ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .memory)
  }

  private func workloadColor(_ status: String) -> Color {
    switch status {
    case "Healthy", "Complete", "Scheduled": ClusterTheme.success
    case "Failed": ClusterTheme.danger
    case "Degraded", "Running": ClusterTheme.warning
    default: ClusterTheme.secondaryText
    }
  }

  private func dateText(_ date: Date?) -> some View {
    Text(formattedDate(date)).monospacedDigit()
  }

  private func formattedDate(_ date: Date?) -> String {
    date?.formatted(date: .abbreviated, time: .shortened) ?? "—"
  }
}

struct SupplementalKubernetesResource: Identifiable, Hashable, Sendable {
  let id: String
  let kind: String
  let namespace: String
  let name: String
  let status: String
  let detail: String
  let created: String
}

struct SupplementalKubernetesData: Sendable {
  let events: [SupplementalKubernetesResource]
  let storage: [SupplementalKubernetesResource]
  let autoscaling: [SupplementalKubernetesResource]

  static let empty = SupplementalKubernetesData(events: [], storage: [], autoscaling: [])
}

struct SupplementalKubernetesLoadResult: Sendable {
  let data: SupplementalKubernetesData
  let issue: String?
}

final class SupplementalKubernetesLoader: @unchecked Sendable {
  private let runner = ProcessRunner()

  func load(context: String) async -> SupplementalKubernetesLoadResult {
    async let events = fetch(context: context, resources: "events")
    async let storage = fetch(
      context: context,
      resources: "persistentvolumeclaims,persistentvolumes,storageclasses.storage.k8s.io"
    )
    async let hpa = fetch(context: context, resources: "horizontalpodautoscalers")
    async let vpa = fetch(context: context, resources: "verticalpodautoscalers.autoscaling.k8s.io")
    let values = await (events: events, storage: storage, hpa: hpa, vpa: vpa)
    let autoscalingResources = values.hpa.resources + values.vpa.resources
    let issues = [values.events.issue, values.storage.issue, values.hpa.issue, values.vpa.issue]
      .compactMap { $0 }
    return SupplementalKubernetesLoadResult(
      data: SupplementalKubernetesData(
        events: values.events.resources,
        storage: values.storage.resources,
        autoscaling: autoscalingResources
      ),
      issue: issues.isEmpty ? nil : issues.joined(separator: " · ")
    )
  }

  func loadAutoscaling(context: String) async
    -> (resources: [SupplementalKubernetesResource], issue: String?)
  {
    async let hpa = fetch(context: context, resources: "horizontalpodautoscalers")
    async let vpa = fetch(context: context, resources: "verticalpodautoscalers.autoscaling.k8s.io")
    let values = await (hpa: hpa, vpa: vpa)
    let issues = [values.hpa.issue, values.vpa.issue].compactMap { $0 }
    return (
      values.hpa.resources + values.vpa.resources,
      issues.isEmpty ? nil : issues.joined(separator: " · ")
    )
  }

  private func fetch(context: String, resources: String) async
    -> (resources: [SupplementalKubernetesResource], issue: String?)
  {
    do {
      let result = try await runner.run(
        tool: "kubectl",
        arguments: [
          "--context", context, "--request-timeout=15s", "get", resources,
          "--all-namespaces", "-o", "json",
        ],
        timeout: 30
      )
      return (Self.parse(result.stdout), nil)
    } catch {
      return ([], error.localizedDescription)
    }
  }

  private static func parse(_ data: Data) -> [SupplementalKubernetesResource] {
    guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
      let items = root["items"] as? [[String: Any]]
    else { return [] }
    return items.compactMap { item in
      guard let metadata = item["metadata"] as? [String: Any],
        let name = metadata["name"] as? String
      else { return nil }
      let kind = item["kind"] as? String ?? "Resource"
      let namespace = metadata["namespace"] as? String ?? "cluster-scoped"
      let statusObject = item["status"] as? [String: Any] ?? [:]
      let spec = item["spec"] as? [String: Any] ?? [:]
      let status: String
      let detail: String
      switch kind {
      case "Event":
        status = item["type"] as? String ?? "Normal"
        detail = item["reason"] as? String ?? item["message"] as? String ?? "—"
      case "PersistentVolume", "PersistentVolumeClaim":
        status = statusObject["phase"] as? String ?? "Unknown"
        detail = spec["storageClassName"] as? String ?? "No storage class"
      case "StorageClass":
        status = "Available"
        detail = item["provisioner"] as? String ?? "—"
      case "HorizontalPodAutoscaler":
        let current = statusObject["currentReplicas"] as? Int ?? 0
        let desired = statusObject["desiredReplicas"] as? Int ?? 0
        let target = spec["scaleTargetRef"] as? [String: Any] ?? [:]
        let targetName = target["name"] as? String ?? "workload"
        status = current == desired ? "Stable" : "Scaling"
        detail = "\(targetName) · replicas \(current)/\(desired)"
      case "VerticalPodAutoscaler":
        let target = spec["targetRef"] as? [String: Any] ?? [:]
        let targetName = target["name"] as? String ?? "workload"
        let policy = spec["updatePolicy"] as? [String: Any] ?? [:]
        status = policy["updateMode"] as? String ?? "Recommendation"
        detail = "\(targetName) · adjusts Pod requests and limits"
      default:
        status = statusObject["phase"] as? String ?? "Available"
        detail = "—"
      }
      return SupplementalKubernetesResource(
        id: "\(namespace)/\(kind)/\(name)",
        kind: kind,
        namespace: namespace,
        name: name,
        status: status,
        detail: detail,
        created: metadata["creationTimestamp"] as? String ?? "—"
      )
    }.sorted { lhs, rhs in
      if lhs.kind != rhs.kind { return lhs.kind < rhs.kind }
      if lhs.namespace != rhs.namespace { return lhs.namespace < rhs.namespace }
      return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
    }
  }
}

struct ResourceContextPanel: View {
  let title: String
  let kind: String
  let status: String
  let statusColor: Color
  let rows: [(String, String)]

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 16) {
        Image(systemName: "info.circle")
          .font(.system(size: 22, weight: .light))
          .foregroundStyle(ClusterTheme.accent)
        VStack(alignment: .leading, spacing: 4) {
          Text(kind.uppercased())
            .font(.system(size: 10, weight: .semibold))
            .tracking(0.7)
            .foregroundStyle(ClusterTheme.secondaryText)
          Text(title)
            .font(.system(size: 17, weight: .semibold, design: .rounded))
            .foregroundStyle(ClusterTheme.primaryText)
            .textSelection(.enabled)
          StatusPill(label: status, color: statusColor)
        }
        Divider().overlay(ClusterTheme.border)
        ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
          VStack(alignment: .leading, spacing: 3) {
            Text(row.0.uppercased())
              .font(.system(size: 9.5, weight: .semibold))
              .tracking(0.55)
              .foregroundStyle(ClusterTheme.mutedText)
            Text(row.1)
              .font(.system(size: 11.5, design: .monospaced))
              .foregroundStyle(ClusterTheme.primaryText)
              .textSelection(.enabled)
          }
        }
        Spacer(minLength: 0)
      }
      .padding(18)
    }
    .background(ClusterTheme.surfaceRaised.opacity(0.35))
  }
}
