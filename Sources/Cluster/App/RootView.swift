import SwiftUI

struct RootView: View {
  @EnvironmentObject private var model: AppModel
  @Environment(\.scenePhase) private var scenePhase
  @State private var columnVisibility: NavigationSplitViewVisibility = .all
  @State private var isTerminalOpen = false

  var body: some View {
    NavigationSplitView(columnVisibility: $columnVisibility) {
      sidebar
        .navigationSplitViewColumnWidth(min: 190, ideal: 220, max: 260)
    } detail: {
      Group {
        if isTerminalOpen {
          VSplitView {
            detail
              .frame(minWidth: 0, maxWidth: .infinity, minHeight: 220, maxHeight: .infinity)
              .background(ClusterTheme.canvas)
            KubernetesTerminalView(onClose: { withAnimation { isTerminalOpen = false } })
              .frame(minHeight: 170, idealHeight: 300, maxHeight: .infinity)
          }
        } else {
          detail
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(ClusterTheme.canvas)
        }
      }
    }
    .background(ClusterTheme.canvas)
    .tint(ClusterTheme.accent)
    .toolbar { toolbar }
    .task { await model.bootstrap() }
    .onChange(of: scenePhase) { _, phase in
      guard phase == .active else { return }
      Task { await model.refreshToolingAndData() }
    }
  }

  private var sidebar: some View {
    VStack(spacing: 0) {
      HStack(spacing: 10) {
        ClusterLogoMark()
          .frame(width: 28, height: 28)
        Text("Cluster")
          .font(.system(size: 16, weight: .semibold, design: .rounded))
          .foregroundStyle(ClusterTheme.primaryText)
        Spacer()
      }
      .padding(.horizontal, 14)
      .padding(.top, 14)
      .padding(.bottom, 10)

      List(selection: $model.selectedSection) {
        ForEach(sectionGroups, id: \.self) { group in
          Section(group) {
            ForEach(AppSection.allCases.filter { $0.group == group }) { section in
              Label(section.title, systemImage: section.systemImage)
                .font(.system(size: 12.5, weight: .medium))
                .tag(section)
            }
          }
        }
      }
      .listStyle(.sidebar)
      .scrollContentBackground(.hidden)

      Divider().overlay(ClusterTheme.border)
      selectedClusterFooter
    }
    .background(ClusterTheme.sidebar)
  }

  private var selectedClusterFooter: some View {
    VStack(alignment: .leading, spacing: 7) {
      Text("ACTIVE CONTEXT")
        .font(.system(size: 9.5, weight: .semibold))
        .tracking(0.7)
        .foregroundStyle(ClusterTheme.mutedText)
      HStack(spacing: 7) {
        Circle()
          .fill(clusterIndicatorColor)
          .frame(width: 7, height: 7)
        Text(model.selectedContext?.name ?? "No context")
          .font(.system(size: 11.5, weight: .medium))
          .foregroundStyle(ClusterTheme.primaryText)
          .lineLimit(1)
        Spacer(minLength: 0)
      }
      if let version = model.clusterData?.snapshot.kubernetesVersion {
        Text(version)
          .font(.system(size: 10.5, design: .monospaced))
          .foregroundStyle(ClusterTheme.secondaryText)
      }
    }
    .padding(14)
  }

  @ViewBuilder
  private var detail: some View {
    switch model.selectedSection ?? .overview {
    case .overview:
      DashboardView()
    case .resources:
      ResourceUsageView()
    case .clusters:
      ClustersView()
    case .kubernetes:
      KubernetesResourcesView()
    case .cloud:
      CloudView()
    case .settings:
      SettingsView()
    }
  }

  @ToolbarContentBuilder
  private var toolbar: some ToolbarContent {
    ToolbarItem(placement: .navigation) {
      Text(model.selectedSection?.title ?? "Cluster")
        .font(.system(size: 13, weight: .semibold))
    }
    ToolbarItemGroup(placement: .primaryAction) {
      Button {
        withAnimation(.easeInOut(duration: 0.18)) { isTerminalOpen.toggle() }
      } label: {
        Image(systemName: isTerminalOpen ? "terminal.fill" : "terminal")
      }
      .help(isTerminalOpen ? "Close Kubernetes terminal" : "Open Kubernetes terminal")
      .disabled(model.selectedContextID == nil)

      if !model.contexts.isEmpty {
        Picker("Context", selection: contextSelection) {
          ForEach(model.contexts) { context in
            Text(context.name).tag(Optional(context.id))
          }
        }
        .labelsHidden()
        .frame(width: 230)
      }

      if model.isLoadingCluster {
        ProgressView()
          .controlSize(.small)
      } else {
        Button {
          Task { await model.refreshCluster() }
        } label: {
          Image(systemName: "arrow.clockwise")
        }
        .help("Refresh selected cluster")
        .disabled(model.selectedContextID == nil)
      }
    }
  }

  private var contextSelection: Binding<String?> {
    Binding(
      get: { model.selectedContextID },
      set: { newValue in
        guard let newValue else { return }
        Task { await model.selectContext(newValue) }
      }
    )
  }

  private var clusterIndicatorColor: Color {
    if model.isLoadingCluster { return ClusterTheme.warning }
    if model.clusterData != nil { return ClusterTheme.success }
    return ClusterTheme.mutedText
  }

  private var sectionGroups: [String] {
    var groups: [String] = []
    for section in AppSection.allCases where !groups.contains(section.group) {
      groups.append(section.group)
    }
    return groups
  }
}

struct ClusterLogoMark: View {
  var body: some View {
    Canvas { context, size in
      let center = CGPoint(x: size.width / 2, y: size.height / 2)
      let points = [
        CGPoint(x: size.width * 0.26, y: size.height * 0.28),
        CGPoint(x: size.width * 0.74, y: size.height * 0.28),
        CGPoint(x: size.width * 0.5, y: size.height * 0.76),
      ]
      for point in points {
        var path = Path()
        path.move(to: center)
        path.addLine(to: point)
        context.stroke(path, with: .color(ClusterTheme.accent.opacity(0.7)), lineWidth: 1.5)
      }
      for point in points + [center] {
        let radius: CGFloat = point == center ? 4.2 : 3.2
        context.fill(
          Path(
            ellipseIn: CGRect(
              x: point.x - radius,
              y: point.y - radius,
              width: radius * 2,
              height: radius * 2
            )),
          with: .color(ClusterTheme.accent)
        )
      }
    }
    .padding(3)
    .background(ClusterTheme.accentSoft)
    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
    .overlay {
      RoundedRectangle(cornerRadius: 7, style: .continuous)
        .stroke(ClusterTheme.border, lineWidth: 1)
    }
    .accessibilityHidden(true)
  }
}
