import Darwin
import SwiftUI

@main
@MainActor
struct ClusterApplication: App {
  @StateObject private var model = AppModel()

  init() {
    if CommandLine.arguments.contains("--cluster-tool-diagnostics") {
      let locator = ToolLocator()
      let kubectl = locator.locate("kubectl", refresh: true) ?? "missing"
      let aws = locator.locate("aws", refresh: true) ?? "missing"
      print("kubectl=\(kubectl)")
      print("aws=\(aws)")
      Darwin.exit(kubectl == "missing" || aws == "missing" ? 2 : 0)
    }
    if CommandLine.arguments.contains("--cluster-smoke-test") {
      print("Cluster native macOS application 0.7.0")
      Darwin.exit(0)
    }
  }

  var body: some Scene {
    WindowGroup("Cluster") {
      RootView()
        .environmentObject(model)
        .preferredColorScheme(.dark)
        .frame(minWidth: 1_080, minHeight: 700)
    }
    .defaultSize(width: 1_360, height: 860)
    .windowStyle(.hiddenTitleBar)
    .windowToolbarStyle(.unifiedCompact)
    .commands {
      CommandGroup(replacing: .appInfo) {
        Button("About Cluster") {
          NSApplication.shared.orderFrontStandardAboutPanel(
            options: [
              .applicationName: "Cluster",
              .applicationVersion: "0.7.0",
              .credits: NSAttributedString(string: "Native Kubernetes and AWS workspace"),
            ]
          )
        }
      }
      CommandMenu("Cluster") {
        Button("Refresh Selected Cluster") {
          Task { await model.refreshCluster() }
        }
        .keyboardShortcut("r", modifiers: .command)
        .disabled(model.selectedContextID == nil || model.isLoadingCluster)

        Button("Refresh AWS Inventory") {
          Task { await model.refreshCloud() }
        }
        .keyboardShortcut("r", modifiers: [.command, .shift])
        .disabled(model.selectedAWSProfileID == nil || model.isLoadingCloud)
      }
    }
  }
}
