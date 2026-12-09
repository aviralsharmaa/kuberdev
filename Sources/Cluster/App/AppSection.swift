import SwiftUI

enum AppSection: String, CaseIterable, Identifiable {
  case overview
  case resources
  case kubernetes
  case cloud
  case clusters
  case settings

  var id: String { rawValue }

  var title: String {
    switch self {
    case .overview: "Overview"
    case .resources: "Resource Usage"
    case .kubernetes: "Kubernetes"
    case .cloud: "AWS Cloud"
    case .clusters: "Clusters"
    case .settings: "Settings"
    }
  }

  var systemImage: String {
    switch self {
    case .overview: "square.grid.2x2"
    case .resources: "gauge.with.dots.needle.67percent"
    case .kubernetes: "point.3.connected.trianglepath.dotted"
    case .cloud: "cloud"
    case .clusters: "server.rack"
    case .settings: "gearshape"
    }
  }

  var group: String {
    switch self {
    case .overview, .resources, .kubernetes, .cloud: "Workspace"
    case .clusters: "Connections"
    case .settings: "Application"
    }
  }
}
