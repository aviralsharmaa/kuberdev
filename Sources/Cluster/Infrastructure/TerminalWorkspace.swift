import Combine
import Foundation

@MainActor
final class TerminalTabModel: ObservableObject, Identifiable {
  let id = UUID()
  let session = EmbeddedTerminalSession()
  @Published var title: String
  @Published var command = "kubectl get pods -A"
  @Published var errorMessage: String?
  @Published var history: [String] = []

  init(number: Int) {
    title = "Terminal \(number)"
  }
}

@MainActor
final class TerminalWorkspace: ObservableObject {
  @Published private(set) var tabs: [TerminalTabModel]
  @Published var selectedID: UUID
  private var nextNumber = 2

  init() {
    let first = TerminalTabModel(number: 1)
    tabs = [first]
    selectedID = first.id
  }

  var selectedTab: TerminalTabModel? {
    tabs.first { $0.id == selectedID }
  }

  func addTab() {
    let tab = TerminalTabModel(number: nextNumber)
    nextNumber += 1
    tabs.append(tab)
    selectedID = tab.id
  }

  func close(_ id: UUID) {
    guard let index = tabs.firstIndex(where: { $0.id == id }) else { return }
    tabs[index].session.stop()
    tabs.remove(at: index)
    if tabs.isEmpty {
      addTab()
    } else if selectedID == id {
      selectedID = tabs[min(index, tabs.count - 1)].id
    }
  }
}
