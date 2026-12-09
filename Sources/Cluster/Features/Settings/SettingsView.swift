import SwiftUI

struct SettingsView: View {
  @EnvironmentObject private var model: AppModel

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 18) {
        SectionTitle(
          title: "Settings",
          subtitle: "Native tooling, security boundaries, and application information"
        )

        VStack(alignment: .leading, spacing: 14) {
          Text("LOCAL TOOLS")
            .font(.system(size: 10.5, weight: .semibold))
            .tracking(0.7)
            .foregroundStyle(ClusterTheme.secondaryText)
          toolRow(name: "kubectl", availability: model.kubectlAvailability)
          Divider().overlay(ClusterTheme.border)
          toolRow(name: "AWS CLI", availability: model.awsAvailability)
          Label(
            "Cluster discovers tools automatically at launch and whenever the app becomes active.",
            systemImage: "wand.and.stars"
          )
          .font(.system(size: 11.5))
          .foregroundStyle(ClusterTheme.secondaryText)
        }
        .clusterPanel()

        VStack(alignment: .leading, spacing: 12) {
          Text("DESKTOP ARCHITECTURE")
            .font(.system(size: 10.5, weight: .semibold))
            .tracking(0.7)
            .foregroundStyle(ClusterTheme.secondaryText)
          architectureRow(
            icon: "swift",
            title: "Native SwiftUI application",
            detail:
              "Cluster uses AppKit and SwiftUI. It has no browser renderer or hosted web interface."
          )
          architectureRow(
            icon: "lock.shield",
            title: "Credentials remain local",
            detail:
              "Cluster delegates authentication to kubeconfig exec plugins and existing AWS CLI sessions."
          )
          architectureRow(
            icon: "eye",
            title: "Read-only inventory",
            detail:
              "This release lists cluster and AWS resources. It does not mutate Kubernetes or cloud infrastructure."
          )
        }
        .clusterPanel()

        VStack(alignment: .leading, spacing: 10) {
          Text("Cluster")
            .font(.system(size: 16, weight: .semibold, design: .rounded))
          Text("Version 0.7.0 · arm64 macOS")
            .font(.system(size: 11.5, design: .monospaced))
            .foregroundStyle(ClusterTheme.secondaryText)
          Text("A native macOS Kubernetes and AWS workspace built by Aviral.")
            .font(.system(size: 12.5))
            .foregroundStyle(ClusterTheme.secondaryText)
        }
        .clusterPanel()
      }
      .padding(ClusterTheme.contentPadding)
    }
    .background(ClusterTheme.canvas)
  }

  private func toolRow(name: String, availability: ToolAvailability) -> some View {
    HStack(spacing: 12) {
      Image(systemName: availability.isAvailable ? "checkmark.circle.fill" : "xmark.circle")
        .foregroundStyle(availability.isAvailable ? ClusterTheme.success : ClusterTheme.warning)
      VStack(alignment: .leading, spacing: 2) {
        Text(name)
          .font(.system(size: 12.5, weight: .semibold))
          .foregroundStyle(ClusterTheme.primaryText)
        Text(toolDescription(availability))
          .font(.system(size: 10.5, design: .monospaced))
          .foregroundStyle(ClusterTheme.secondaryText)
          .textSelection(.enabled)
      }
      Spacer()
    }
  }

  private func toolDescription(_ availability: ToolAvailability) -> String {
    switch availability {
    case .checking: "Checking…"
    case .available(let path): path
    case .unavailable: "Could not be found in standard macOS install locations"
    }
  }

  private func architectureRow(icon: String, title: String, detail: String) -> some View {
    HStack(alignment: .top, spacing: 12) {
      Image(systemName: icon)
        .frame(width: 20)
        .foregroundStyle(ClusterTheme.accent)
      VStack(alignment: .leading, spacing: 3) {
        Text(title)
          .font(.system(size: 12.5, weight: .semibold))
          .foregroundStyle(ClusterTheme.primaryText)
        Text(detail)
          .font(.system(size: 11.5))
          .foregroundStyle(ClusterTheme.secondaryText)
      }
    }
  }
}
