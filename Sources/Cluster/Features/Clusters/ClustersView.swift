import SwiftUI

struct ClustersView: View {
  @EnvironmentObject private var model: AppModel

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      HStack {
        SectionTitle(
          title: "Kubernetes contexts",
          subtitle: "Read directly from your active kubeconfig"
        )
        Spacer()
        Button {
          Task { await model.loadContexts() }
        } label: {
          Label("Reload kubeconfig", systemImage: "arrow.clockwise")
        }
        .buttonStyle(.bordered)
      }

      if model.contexts.isEmpty {
        ClusterEmptyState(
          title: "No contexts found",
          message: "Configure kubectl, then reload the kubeconfig.",
          systemImage: "point.3.connected.trianglepath.dotted"
        )
        .clusterPanel()
      } else {
        Table(model.contexts, selection: contextSelection) {
          TableColumn("") { context in
            Image(systemName: context.isCurrent ? "checkmark.circle.fill" : "circle")
              .foregroundStyle(context.isCurrent ? ClusterTheme.success : ClusterTheme.mutedText)
          }
          .width(28)
          TableColumn("Context", value: \.name)
          TableColumn("Cluster", value: \.clusterName)
          TableColumn("Namespace") { context in
            Text(context.namespace ?? "default")
          }
          TableColumn("Identity", value: \.userName)
          TableColumn("API server") { context in
            Text(context.server ?? "—")
              .font(.system(size: 11, design: .monospaced))
              .foregroundStyle(ClusterTheme.secondaryText)
          }
        }
        .tableStyle(.inset(alternatesRowBackgrounds: false))
        .clusterPanel(padding: 0)
      }
    }
    .padding(ClusterTheme.contentPadding)
    .background(ClusterTheme.canvas)
  }

  private var contextSelection: Binding<String?> {
    Binding(
      get: { model.selectedContextID },
      set: { contextID in
        guard let contextID else { return }
        Task { await model.selectContext(contextID) }
      }
    )
  }
}
