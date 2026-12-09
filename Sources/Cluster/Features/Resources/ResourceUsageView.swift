import SwiftUI

struct ResourceUsageView: View {
  @EnvironmentObject private var model: AppModel
  @State private var selectedNamespace = "All namespaces"
  @State private var selectedMetricID: String?
  @State private var autoscalers: [SupplementalKubernetesResource] = []
  @State private var autoscalingIssue: String?

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      header
      if let data = model.clusterData {
        ScrollView {
          VStack(alignment: .leading, spacing: 18) {
            utilizationSummary(data)
            alerts(data.metrics.alerts)
            podUsage(data)
            autoscalingGuidance
            if let issue = data.metrics.issue {
              IssueBanner(message: "Metrics unavailable or partial: \(issue)")
            }
          }
        }
      } else {
        ClusterEmptyState(
          title: "No cluster selected",
          message: "Choose a context to inspect CPU, memory, restarts, and autoscaling.",
          systemImage: "gauge.with.dots.needle.67percent"
        )
      }
    }
    .padding(ClusterTheme.contentPadding)
    .background(ClusterTheme.canvas)
    .task(id: model.selectedContextID) { await loadAutoscalers() }
  }

  private var header: some View {
    HStack(alignment: .bottom, spacing: 12) {
      SectionTitle(
        title: "Resource usage",
        subtitle: "CPU, memory, requests, limits, OOMKills, restarts, HPA, and VPA context"
      )
      Spacer()
      if let data = model.clusterData {
        Picker("Namespace", selection: $selectedNamespace) {
          Text("All namespaces").tag("All namespaces")
          ForEach(data.namespaces.map(\.name), id: \.self) { Text($0).tag($0) }
        }
        .frame(width: 190)
      }
      Button {
        Task { await model.refreshCluster() }
      } label: {
        Label("Refresh metrics", systemImage: "arrow.clockwise")
      }
      .buttonStyle(.bordered)
    }
  }

  private func utilizationSummary(_ data: ClusterData) -> some View {
    let nodes = data.metrics.nodes
    let cpu = nodes.isEmpty ? nil : nodes.map(\.cpuPercent).reduce(0, +) / Double(nodes.count)
    let memory = nodes.isEmpty ? nil : nodes.map(\.memoryPercent).reduce(0, +) / Double(nodes.count)
    return HStack(alignment: .top, spacing: 12) {
      DonutUsageChart(
        title: "Node CPU",
        percent: cpu,
        detail: nodes.isEmpty ? "Metrics Server required" : "Average across \(nodes.count) nodes"
      )
      DonutUsageChart(
        title: "Node memory",
        percent: memory,
        detail: nodes.isEmpty ? "Metrics Server required" : "Average across \(nodes.count) nodes"
      )
      VStack(alignment: .leading, spacing: 10) {
        SectionTitle(
          title: "How to read this", subtitle: "Capacity context for new Kubernetes users")
        explanation("Usage", "What containers consume right now from Metrics Server.")
        explanation("Request", "What the scheduler reserves when placing a Pod on a Node.")
        explanation(
          "Limit", "The maximum configured for a container. Memory above it can cause OOMKilled.")
        explanation("75% alert", "A warning before a Pod or Node reaches its configured ceiling.")
        explanation(
          "Service", "Services route traffic; their backing Pods are what consume CPU and memory.")
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .clusterPanel()
    }
  }

  @ViewBuilder
  private func alerts(_ alerts: [ResourceAlert]) -> some View {
    let visible = alerts.filter { namespaceMatches($0.namespace) }
    if !visible.isEmpty {
      VStack(alignment: .leading, spacing: 9) {
        SectionTitle(
          title: "Resource alerts", subtitle: "Usage above 75%, OOMKills, and repeated restarts")
        ForEach(visible) { alert in
          Button {
            model.navigateToResource(for: alert)
          } label: {
            ResourceAlertProgressRow(alert: alert)
          }
          .buttonStyle(.plain)
          .help("Open \(alert.resource) in Kubernetes")
        }
      }
    }
  }

  private func podUsage(_ data: ClusterData) -> some View {
    let metrics = data.metrics.pods.filter { namespaceMatches($0.namespace) }
    return VStack(alignment: .leading, spacing: 10) {
      SectionTitle(
        title: "Pod CPU and memory",
        subtitle: "Compare live usage with requests and limits; click a row for issue context"
      )
      if metrics.isEmpty {
        ClusterEmptyState(
          title: "Pod metrics unavailable",
          message:
            "Install Metrics Server or grant access to metrics.k8s.io. Cluster still shows requests, limits, OOMKills, and restarts from Pod status.",
          systemImage: "chart.bar.xaxis"
        )
        .frame(height: 190)
        .clusterPanel()
      } else {
        HSplitView {
          Table(metrics, selection: $selectedMetricID) {
            TableColumn("Namespace", value: \.namespace)
            TableColumn("Pod", value: \.name)
            TableColumn("Owner") { item in Text(owner(item, data: data)) }.width(115)
            TableColumn("Services") { item in Text(services(item, data: data)) }.width(120)
            TableColumn("CPU used") { item in Text(formatCPU(item.cpuMillicores)).monospacedDigit()
            }.width(78)
            TableColumn("CPU req / limit") { item in
              Text(cpuConfiguration(item, data: data)).monospacedDigit()
            }
            TableColumn("CPU %") { item in utilizationText(item.cpuPercentOfLimit) }.width(62)
            TableColumn("Memory used") { item in
              Text(formatBytes(item.memoryBytes)).monospacedDigit()
            }.width(90)
            TableColumn("Memory req / limit") { item in
              Text(memoryConfiguration(item, data: data)).monospacedDigit()
            }
            TableColumn("Memory %") { item in utilizationText(item.memoryPercentOfLimit) }.width(72)
          }
          if metrics.contains(where: { $0.id == selectedMetricID }) {
            ZStack(alignment: .topTrailing) {
              metricDetail(data)
                .frame(minWidth: 275, idealWidth: 310, maxWidth: 350)
              Button {
                selectedMetricID = nil
              } label: {
                Image(systemName: "xmark")
              }
              .buttonStyle(.plain)
              .padding(10)
              .help("Close Pod resource details")
            }
          }
        }
        .frame(minHeight: 280)
        .clusterPanel(padding: 0)
      }
    }
  }

  @ViewBuilder
  private func metricDetail(_ data: ClusterData) -> some View {
    if let metric = data.metrics.pods.first(where: { $0.id == selectedMetricID }),
      let pod = data.pods.first(where: {
        $0.namespace == metric.namespace && $0.name == metric.name
      })
    {
      ResourceContextPanel(
        title: pod.name,
        kind: "Pod resources",
        status: pod.oomKilledContainers.isEmpty ? pod.phase : "OOMKilled",
        statusColor: pod.oomKilledContainers.isEmpty ? ClusterTheme.success : ClusterTheme.danger,
        rows: [
          ("Namespace", pod.namespace),
          ("Owner", "\(pod.ownerKind)/\(pod.ownerName)"),
          (
            "Services",
            pod.services.isEmpty
              ? "No matching Service selector" : pod.services.joined(separator: ", ")
          ),
          ("CPU used", formatCPU(metric.cpuMillicores)),
          ("CPU request", formatCPU(pod.cpuRequestMillicores)),
          ("CPU limit", formatCPU(pod.cpuLimitMillicores)),
          ("Memory used", formatBytes(metric.memoryBytes)),
          ("Memory request", formatBytes(pod.memoryRequestBytes)),
          ("Memory limit", formatBytes(pod.memoryLimitBytes)),
          ("Restarts", "\(pod.restarts)"),
          (
            "OOMKilled containers",
            pod.oomKilledContainers.joined(separator: ", ").nilIfEmpty ?? "None"
          ),
        ]
      )
    } else {
      ClusterEmptyState(
        title: "Select a Pod",
        message: "Click a row to compare current usage with requests and limits.",
        systemImage: "chart.xyaxis.line"
      )
    }
  }

  private var autoscalingGuidance: some View {
    VStack(alignment: .leading, spacing: 10) {
      SectionTitle(
        title: "Autoscaling context",
        subtitle: "HPA changes replica count; VPA recommends or changes Pod requests and limits"
      )
      if autoscalers.isEmpty {
        Text(autoscalingIssue ?? "No HPA or VPA resources are visible in this context.")
          .font(.system(size: 12))
          .foregroundStyle(ClusterTheme.secondaryText)
          .clusterPanel()
      } else {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 260), spacing: 10)], spacing: 10) {
          ForEach(autoscalers.filter { namespaceMatches($0.namespace) }) { scaler in
            VStack(alignment: .leading, spacing: 7) {
              HStack {
                StatusPill(label: scaler.kind, color: ClusterTheme.accent)
                Spacer()
                Text(scaler.status).font(.system(size: 11, design: .monospaced))
              }
              Text(scaler.name).font(.system(size: 13, weight: .semibold))
              Text("\(scaler.namespace) · \(scaler.detail)")
                .font(.system(size: 11))
                .foregroundStyle(ClusterTheme.secondaryText)
            }
            .clusterPanel(padding: 12)
          }
        }
      }
    }
  }

  private func loadAutoscalers() async {
    guard let context = model.selectedContextID else { return }
    let result = await SupplementalKubernetesLoader().loadAutoscaling(context: context)
    autoscalers = result.resources
    autoscalingIssue = result.issue
  }

  private func namespaceMatches(_ namespace: String) -> Bool {
    selectedNamespace == "All namespaces" || namespace == selectedNamespace
  }

  private func owner(_ metric: PodResourceMetric, data: ClusterData) -> String {
    guard
      let pod = data.pods.first(where: {
        $0.namespace == metric.namespace && $0.name == metric.name
      })
    else { return "—" }
    return "\(pod.ownerKind)/\(pod.ownerName)"
  }

  private func services(_ metric: PodResourceMetric, data: ClusterData) -> String {
    guard
      let pod = data.pods.first(where: {
        $0.namespace == metric.namespace && $0.name == metric.name
      })
    else { return "—" }
    return pod.services.isEmpty ? "—" : pod.services.joined(separator: ", ")
  }

  private func cpuConfiguration(_ metric: PodResourceMetric, data: ClusterData) -> String {
    guard
      let pod = data.pods.first(where: {
        $0.namespace == metric.namespace && $0.name == metric.name
      })
    else { return "—" }
    return "\(formatCPU(pod.cpuRequestMillicores)) / \(formatCPU(pod.cpuLimitMillicores))"
  }

  private func memoryConfiguration(_ metric: PodResourceMetric, data: ClusterData) -> String {
    guard
      let pod = data.pods.first(where: {
        $0.namespace == metric.namespace && $0.name == metric.name
      })
    else { return "—" }
    return "\(formatBytes(pod.memoryRequestBytes)) / \(formatBytes(pod.memoryLimitBytes))"
  }

  private func utilizationText(_ value: Double?) -> some View {
    let text = value.map { "\(Int($0.rounded()))%" } ?? "No limit"
    let color: Color =
      value.map {
        $0 >= 90 ? ClusterTheme.danger : $0 >= 75 ? ClusterTheme.warning : ClusterTheme.primaryText
      }
      ?? ClusterTheme.mutedText
    return Text(text).monospacedDigit().foregroundStyle(color)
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

  private func explanation(_ label: String, _ text: String) -> some View {
    HStack(alignment: .top, spacing: 8) {
      Text(label).font(.system(size: 11.5, weight: .semibold)).frame(width: 62, alignment: .leading)
      Text(text).font(.system(size: 11.5)).foregroundStyle(ClusterTheme.secondaryText)
    }
  }
}

struct DonutUsageChart: View {
  let title: String
  let percent: Double?
  let detail: String
  var centerLabel = "USED"

  private var value: Double { min(max(percent ?? 0, 0), 100) }
  private var color: Color {
    value >= 90 ? ClusterTheme.danger : value >= 75 ? ClusterTheme.warning : ClusterTheme.accent
  }

  var body: some View {
    VStack(spacing: 10) {
      ZStack {
        Circle().stroke(ClusterTheme.border, lineWidth: 13)
        Circle()
          .trim(from: 0, to: value / 100)
          .stroke(color, style: StrokeStyle(lineWidth: 13, lineCap: .round))
          .rotationEffect(.degrees(-90))
        VStack(spacing: 2) {
          Text(percent.map { "\(Int($0.rounded()))%" } ?? "—")
            .font(.system(size: 24, weight: .semibold, design: .rounded))
            .monospacedDigit()
          Text(centerLabel).font(.system(size: 9, weight: .semibold)).tracking(0.6)
            .foregroundStyle(ClusterTheme.secondaryText)
        }
      }
      .frame(width: 132, height: 132)
      Text(title).font(.system(size: 13, weight: .semibold))
      Text(detail).font(.system(size: 10.5)).foregroundStyle(ClusterTheme.secondaryText)
        .lineLimit(1)
    }
    .frame(width: 190)
    .clusterPanel()
  }
}

struct ResourceAlertProgressRow: View {
  let alert: ResourceAlert

  private var color: Color {
    alert.severity == .critical ? ClusterTheme.danger : ClusterTheme.warning
  }

  private var value: Double {
    min(max(alert.utilizationPercent ?? (alert.severity == .critical ? 100 : 75), 0), 100)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 9) {
        Image(
          systemName: alert.severity == .critical
            ? "exclamationmark.octagon.fill" : "exclamationmark.triangle.fill"
        )
        .foregroundStyle(color)
        VStack(alignment: .leading, spacing: 2) {
          Text("\(alert.namespace)/\(alert.resource)")
            .font(.system(size: 12.5, weight: .semibold))
            .foregroundStyle(ClusterTheme.primaryText)
          Text(alert.message)
            .font(.system(size: 11.5))
            .foregroundStyle(ClusterTheme.secondaryText)
        }
        Spacer()
        Text("\(Int(value.rounded()))%")
          .font(.system(size: 12, weight: .semibold, design: .monospaced))
          .foregroundStyle(color)
        Image(systemName: "arrow.right")
          .foregroundStyle(ClusterTheme.mutedText)
      }
      ProgressView(value: value, total: 100)
        .progressViewStyle(.linear)
        .tint(color)
    }
    .clusterPanel(padding: 11)
  }
}

extension String {
  fileprivate var nilIfEmpty: String? { isEmpty ? nil : self }
}
