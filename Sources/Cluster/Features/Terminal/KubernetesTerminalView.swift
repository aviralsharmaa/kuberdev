import SwiftUI

struct KubernetesTerminalView: View {
  @EnvironmentObject private var model: AppModel
  let onClose: () -> Void
  @StateObject private var workspace = TerminalWorkspace()

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 9) {
        Image(systemName: "terminal.fill")
          .foregroundStyle(ClusterTheme.accent)
        Text("Terminal")
          .font(.system(size: 12.5, weight: .semibold))
        StatusPill(label: model.selectedContext?.name ?? "No context", color: ClusterTheme.accent)
        Spacer()
        if workspace.selectedTab?.session.isRunning == true {
          Text("Running").font(.system(size: 10.5)).foregroundStyle(ClusterTheme.warning)
        }
        Button(action: onClose) { Image(systemName: "xmark") }
          .buttonStyle(.plain)
          .help("Close terminal panel")
      }
      .padding(.horizontal, 12)
      .padding(.vertical, 7)
      .background(ClusterTheme.surfaceRaised)

      terminalTabs
      Divider().overlay(ClusterTheme.border)

      if let tab = workspace.selectedTab {
        TerminalPane(tab: tab)
          .environmentObject(model)
      }
    }
  }

  private var terminalTabs: some View {
    ScrollView(.horizontal, showsIndicators: false) {
      HStack(spacing: 4) {
        ForEach(workspace.tabs) { tab in
          HStack(spacing: 6) {
            Button {
              workspace.selectedID = tab.id
            } label: {
              HStack(spacing: 5) {
                Circle()
                  .fill(tab.session.isRunning ? ClusterTheme.warning : ClusterTheme.mutedText)
                  .frame(width: 6, height: 6)
                Text(tab.title)
                  .font(.system(size: 11.5, weight: .medium))
              }
            }
            .buttonStyle(.plain)
            Button {
              workspace.close(tab.id)
            } label: {
              Image(systemName: "xmark")
                .font(.system(size: 9, weight: .semibold))
            }
            .buttonStyle(.plain)
          }
          .padding(.horizontal, 9)
          .padding(.vertical, 6)
          .background(workspace.selectedID == tab.id ? ClusterTheme.surfaceRaised : Color.clear)
          .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        Button {
          workspace.addTab()
        } label: {
          Image(systemName: "plus")
        }
        .buttonStyle(.plain)
        .padding(7)
        .help("New terminal")
      }
      .padding(.horizontal, 10)
      .padding(.vertical, 4)
    }
    .background(ClusterTheme.surface)
  }
}

private struct TerminalPane: View {
  @EnvironmentObject private var model: AppModel
  @ObservedObject var tab: TerminalTabModel
  @ObservedObject private var session: EmbeddedTerminalSession
  @State private var pendingCommand: ParsedTerminalCommand?
  @State private var showWriteConfirmation = false
  @FocusState private var commandFocused: Bool

  private let parser = TerminalCommandParser()

  init(tab: TerminalTabModel) {
    self.tab = tab
    session = tab.session
  }

  var body: some View {
    VStack(spacing: 0) {
      GeometryReader { geometry in
        ScrollViewReader { proxy in
          ScrollView([.vertical, .horizontal]) {
            VStack(alignment: .leading, spacing: 0) {
              Text(session.output)
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundStyle(ClusterTheme.primaryText)
                .textSelection(.enabled)
                .multilineTextAlignment(.leading)
                .frame(
                  minWidth: max(0, geometry.size.width - 20),
                  alignment: .topLeading
                )
              Color.clear.frame(height: 1).id("terminal-bottom-\(tab.id)")
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
          }
          .background(Color.black.opacity(0.5))
          .onChange(of: session.output) { _, _ in
            proxy.scrollTo("terminal-bottom-\(tab.id)", anchor: .bottom)
          }
        }
      }

      Divider().overlay(ClusterTheme.border)

      VStack(alignment: .leading, spacing: 6) {
        HStack(spacing: 8) {
          Text("$")
            .font(.system(size: 12, weight: .semibold, design: .monospaced))
            .foregroundStyle(ClusterTheme.accent)
          TextField("Any shell or kubectl command · Tab to complete", text: $tab.command)
            .textFieldStyle(.roundedBorder)
            .font(.system(size: 12, design: .monospaced))
            .focused($commandFocused)
            .onSubmit { prepareRun() }
            .onKeyPress(.tab) {
              completeCommand()
              return .handled
            }
            .disabled(session.isRunning)
          Button("Run") { prepareRun() }
            .buttonStyle(.borderedProminent)
            .disabled(model.selectedContextID == nil || session.isRunning)
          if session.isRunning {
            Button("Stop") { session.stop() }
              .buttonStyle(.bordered)
          }
          Button("Clear") { session.clear() }
            .buttonStyle(.plain)
        }

        HStack(spacing: 8) {
          Text("Tab: autocomplete")
          Text("·")
          Text("sudo: macOS administrator prompt")
          Spacer()
          ForEach(tab.history.prefix(3), id: \.self) { item in
            Button(item) { tab.command = item }
              .buttonStyle(.plain)
              .lineLimit(1)
          }
        }
        .font(.system(size: 10.5))
        .foregroundStyle(ClusterTheme.secondaryText)

        if let errorMessage = tab.errorMessage {
          Text(errorMessage).font(.system(size: 10.5)).foregroundStyle(ClusterTheme.warning)
        }
      }
      .padding(8)
      .background(ClusterTheme.canvas)
    }
    .confirmationDialog(
      "Run a command that can change the cluster or this Mac?",
      isPresented: $showWriteConfirmation,
      titleVisibility: .visible
    ) {
      Button("Run command", role: .destructive) { runPendingCommand() }
      Button("Cancel", role: .cancel) { pendingCommand = nil }
    } message: {
      Text(pendingCommand?.displayCommand ?? "")
    }
    .onAppear { commandFocused = true }
  }

  private func prepareRun() {
    tab.errorMessage = nil
    do {
      let parsed = try parser.parse(tab.command)
      pendingCommand = parsed
      if parsed.requiresConfirmation { showWriteConfirmation = true } else { runPendingCommand() }
    } catch {
      tab.errorMessage = error.localizedDescription
    }
  }

  private func runPendingCommand() {
    guard let context = model.selectedContextID, let parsed = pendingCommand else { return }
    do {
      try session.run(context: context, command: parsed)
      let value = parsed.displayCommand
      if !tab.history.contains(value) { tab.history.insert(value, at: 0) }
      pendingCommand = nil
      tab.command = ""
    } catch {
      tab.errorMessage = error.localizedDescription
    }
  }

  private func completeCommand() {
    let commands = [
      "kubectl get pods -A", "kubectl get services -A", "kubectl get events -A",
      "kubectl top pods -A", "kubectl top nodes", "kubectl describe pod ",
      "kubectl logs -f ", "kubectl port-forward service/", "aws sts get-caller-identity",
      "ls -la", "pwd", "sudo ",
    ]
    if let full = commands.first(where: { $0.hasPrefix(tab.command) && $0 != tab.command }) {
      tab.command = full
      return
    }

    let token = tab.command.split(separator: " ").last.map(String.init) ?? ""
    let dynamic =
      (model.clusterData?.namespaces.map(\.name) ?? [])
      + (model.clusterData?.pods.map(\.name) ?? [])
      + (model.clusterData?.networkResources.map(\.name) ?? [])
    guard let match = dynamic.first(where: { $0.hasPrefix(token) && $0 != token }) else { return }
    if let range = tab.command.range(of: token, options: .backwards) {
      tab.command.replaceSubrange(range, with: match)
    }
  }
}
