import SwiftUI

struct DashboardView: View {
  @EnvironmentObject private var model: AppModel

  private let columns = [
    GridItem(.adaptive(minimum: 185, maximum: 260), spacing: 12)
  ]

  var body: some View {
    Group {
      if !model.kubectlAvailability.isAvailable {
        ClusterEmptyState(
          title: "kubectl was not found",
          message: "Install kubectl and configure a kubeconfig to inspect real clusters.",
          systemImage: "terminal"
        )
      } else if model.contexts.isEmpty && !model.isLoadingCluster {
        ClusterEmptyState(
          title: "No Kubernetes contexts",
          message: "Add a cluster to ~/.kube/config, then refresh Cluster.",
          systemImage: "point.3.connected.trianglepath.dotted"
        )
      } else if let data = model.clusterData {
        dashboard(data)
      } else if model.isLoadingCluster {
        ProgressView("Loading cluster inventory…")
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        ClusterEmptyState(
          title: "Select a cluster",
          message: "Choose a kubeconfig context from the toolbar.",
          systemImage: "cursorarrow.click"
        )
      }
    }
    .background(ClusterTheme.canvas)
  }

  private func dashboard(_ data: ClusterData) -> some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 18) {
        HStack(alignment: .firstTextBaseline) {
          SectionTitle(
            title: model.selectedContext?.name ?? "Cluster overview",
            subtitle: "Live Kubernetes inventory from your current kubeconfig permissions"
          )
          Spacer()
          Text("Updated \(data.snapshot.updatedAt.formatted(date: .omitted, time: .shortened))")
            .font(.system(size: 11))
            .foregroundStyle(ClusterTheme.mutedText)
        }

        if let error = model.clusterError {
          IssueBanner(message: error)
        }

        LazyVGrid(columns: columns, alignment: .leading, spacing: 12) {
          MetricCard(
            title: "Nodes",
            value: "\(data.snapshot.readyNodes)/\(data.snapshot.totalNodes)",
            detail: "Ready",
            systemImage: "server.rack",
            tint: data.snapshot.readyNodes == data.snapshot.totalNodes
              ? ClusterTheme.success : ClusterTheme.warning
          )
          MetricCard(
            title: "Pods",
            value: "\(data.snapshot.runningPods)/\(data.snapshot.totalPods)",
            detail: "Running",
            systemImage: "shippingbox"
          )
          MetricCard(
            title: "Workloads",
            value: "\(data.snapshot.workloads)",
            detail: "Deployments, StatefulSets, DaemonSets",
            systemImage: "square.stack.3d.up"
          )
          MetricCard(
            title: "Namespaces",
            value: "\(data.snapshot.namespaces)",
            detail: data.snapshot.kubernetesVersion,
            systemImage: "folder"
          )
          MetricCard(
            title: "Warnings",
            value: "\(data.snapshot.warningEvents)",
            detail: "Current warning events",
            systemImage: "exclamationmark.triangle",
            tint: data.snapshot.warningEvents == 0 ? ClusterTheme.success : ClusterTheme.warning
          )
        }

        SectionTitle(
          title: "Cluster health",
          subtitle: "Donut charts show readiness and live resource pressure")
        HStack(alignment: .top, spacing: 12) {
          DonutUsageChart(
            title: "Pods running",
            percent: ratio(data.snapshot.runningPods, data.snapshot.totalPods),
            detail: "\(data.snapshot.runningPods) of \(data.snapshot.totalPods)",
            centerLabel: "RUNNING"
          )
          DonutUsageChart(
            title: "Nodes ready",
            percent: ratio(data.snapshot.readyNodes, data.snapshot.totalNodes),
            detail: "\(data.snapshot.readyNodes) of \(data.snapshot.totalNodes)",
            centerLabel: "READY"
          )
          DonutUsageChart(
            title: "Node CPU",
            percent: average(data.metrics.nodes.map(\.cpuPercent)),
            detail: data.metrics.nodes.isEmpty ? "Metrics unavailable" : "Live average"
          )
          DonutUsageChart(
            title: "Node memory",
            percent: average(data.metrics.nodes.map(\.memoryPercent)),
            detail: data.metrics.nodes.isEmpty ? "Metrics unavailable" : "Live average"
          )
        }

        if !data.metrics.alerts.isEmpty {
          VStack(alignment: .leading, spacing: 8) {
            SectionTitle(
              title: "Immediate resource issues",
              subtitle: "OOMKills, restarts, and usage above 75%")
            ForEach(data.metrics.alerts.prefix(5)) { alert in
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

        HStack(alignment: .top, spacing: 12) {
          deploymentPanel(data)
          accessPanel(data)
        }

        if !data.issues.isEmpty {
          VStack(alignment: .leading, spacing: 8) {
            SectionTitle(
              title: "Access issues",
              subtitle: "Cluster continues showing every resource your current RBAC permits"
            )
            ForEach(data.issues, id: \.self) { issue in
              IssueBanner(message: issue)
            }
          }
        }
      }
      .padding(ClusterTheme.contentPadding)
    }
  }

  private func deploymentPanel(_ data: ClusterData) -> some View {
    VStack(alignment: .leading, spacing: 12) {
      SectionTitle(title: "Workload health", subtitle: "A quick view of degraded controllers")
      let degraded = data.workloads.filter { $0.status == "Degraded" }
      if degraded.isEmpty {
        HStack(spacing: 9) {
          Image(systemName: "checkmark.circle.fill")
            .foregroundStyle(ClusterTheme.success)
          Text("No degraded workloads in the visible inventory")
            .font(.system(size: 12.5, weight: .medium))
            .foregroundStyle(ClusterTheme.primaryText)
        }
        .padding(.vertical, 8)
      } else {
        ForEach(degraded.prefix(5)) { workload in
          HStack {
            VStack(alignment: .leading, spacing: 2) {
              Text(workload.name)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(ClusterTheme.primaryText)
              Text("\(workload.namespace) · \(workload.kind)")
                .font(.system(size: 10.5))
                .foregroundStyle(ClusterTheme.secondaryText)
            }
            Spacer()
            StatusPill(label: workload.readyDisplay, color: ClusterTheme.warning)
          }
        }
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .clusterPanel()
  }

  private func accessPanel(_ data: ClusterData) -> some View {
    VStack(alignment: .leading, spacing: 12) {
      SectionTitle(title: "Deployment surface", subtitle: "Where this context points")
      infoRow(label: "Context", value: model.selectedContext?.name ?? "—")
      infoRow(label: "Cluster", value: model.selectedContext?.clusterName ?? "—")
      infoRow(label: "API server", value: model.selectedContext?.server ?? "—")
      infoRow(label: "Identity", value: model.selectedContext?.userName ?? "—")
      infoRow(
        label: "External endpoints", value: "\(data.networkResources.filter(\.isExternal).count)")
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .clusterPanel()
  }

  private func ratio(_ value: Int, _ total: Int) -> Double? {
    guard total > 0 else { return nil }
    return Double(value) / Double(total) * 100
  }

  private func average(_ values: [Double]) -> Double? {
    guard !values.isEmpty else { return nil }
    return values.reduce(0, +) / Double(values.count)
  }

  private func infoRow(label: String, value: String) -> some View {
    HStack(alignment: .top, spacing: 12) {
      Text(label)
        .font(.system(size: 11))
        .foregroundStyle(ClusterTheme.secondaryText)
        .frame(width: 92, alignment: .leading)
      Text(value)
        .font(.system(size: 11.5, design: .monospaced))
        .foregroundStyle(ClusterTheme.primaryText)
        .lineLimit(2)
        .textSelection(.enabled)
      Spacer(minLength: 0)
    }
  }
}
