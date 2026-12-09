import Foundation

struct ClusterContext: Identifiable, Hashable, Sendable {
  let name: String
  let clusterName: String
  let userName: String
  let namespace: String?
  let server: String?
  let isCurrent: Bool

  var id: String { name }
}

struct ClusterSnapshot: Sendable {
  let kubernetesVersion: String
  let readyNodes: Int
  let totalNodes: Int
  let runningPods: Int
  let totalPods: Int
  let namespaces: Int
  let workloads: Int
  let warningEvents: Int
  let updatedAt: Date

  static let empty = ClusterSnapshot(
    kubernetesVersion: "Unknown",
    readyNodes: 0,
    totalNodes: 0,
    runningPods: 0,
    totalPods: 0,
    namespaces: 0,
    workloads: 0,
    warningEvents: 0,
    updatedAt: .now
  )
}

struct WorkloadSummary: Identifiable, Hashable, Sendable {
  let id: String
  let kind: String
  let namespace: String
  let name: String
  let ready: Int
  let desired: Int
  let status: String

  var readyDisplay: String { "\(ready)/\(desired)" }
}

struct NetworkResourceSummary: Identifiable, Hashable, Sendable {
  let id: String
  let kind: String
  let namespace: String
  let name: String
  let exposure: String
  let endpoint: String
  let ports: String
  let portNumbers: [Int]

  var isExternal: Bool {
    !endpoint.isEmpty && endpoint != "—"
  }
}

struct NodeSummary: Identifiable, Hashable, Sendable {
  let id: String
  let name: String
  let ready: Bool
  let kubeletVersion: String
  let osImage: String
  let architecture: String
  let providerID: String
  let internalIP: String
  let createdAt: Date?
}

struct PodSummary: Identifiable, Hashable, Sendable {
  let id: String
  let namespace: String
  let name: String
  let phase: String
  let nodeName: String
  let podIP: String
  let ownerKind: String
  let ownerName: String
  let services: [String]
  let containers: Int
  let readyContainers: Int
  let restarts: Int
  let oomKilledContainers: [String]
  let cpuRequestMillicores: Double
  let cpuLimitMillicores: Double
  let memoryRequestBytes: Double
  let memoryLimitBytes: Double
  let createdAt: Date?

  var readiness: String { "\(readyContainers)/\(containers)" }
}

struct PodResourceMetric: Identifiable, Hashable, Sendable {
  let namespace: String
  let name: String
  let cpuMillicores: Double
  let memoryBytes: Double
  let cpuPercentOfLimit: Double?
  let memoryPercentOfLimit: Double?

  var id: String { "\(namespace)/\(name)" }
}

struct NodeResourceMetric: Identifiable, Hashable, Sendable {
  let name: String
  let cpuMillicores: Double
  let cpuPercent: Double
  let memoryBytes: Double
  let memoryPercent: Double

  var id: String { name }
}

struct KubernetesResourceFocus: Equatable, Sendable {
  let id: UUID
  let tab: String
  let namespace: String
  let resource: String
}

struct ResourceAlert: Identifiable, Hashable, Sendable {
  enum Severity: String, Hashable, Sendable {
    case warning
    case critical
  }

  let id: String
  let severity: Severity
  let namespace: String
  let resource: String
  let message: String
  let utilizationPercent: Double?
}

struct ClusterResourceMetrics: Sendable {
  let pods: [PodResourceMetric]
  let nodes: [NodeResourceMetric]
  let alerts: [ResourceAlert]
  let issue: String?

  static let empty = ClusterResourceMetrics(pods: [], nodes: [], alerts: [], issue: nil)
}

struct NamespaceSummary: Identifiable, Hashable, Sendable {
  let id: String
  let name: String
  let phase: String
  let createdAt: Date?
}

struct ConfigMapSummary: Identifiable, Hashable, Sendable {
  let id: String
  let namespace: String
  let name: String
  let createdAt: Date?
}

struct SecretSummary: Identifiable, Hashable, Sendable {
  let id: String
  let namespace: String
  let name: String
  let type: String
  let createdAt: Date?
}

struct ClusterData: Sendable {
  let snapshot: ClusterSnapshot
  let nodes: [NodeSummary]
  let pods: [PodSummary]
  let workloads: [WorkloadSummary]
  let namespaces: [NamespaceSummary]
  let networkResources: [NetworkResourceSummary]
  let configMaps: [ConfigMapSummary]
  let secrets: [SecretSummary]
  let metrics: ClusterResourceMetrics
  let issues: [String]

  static let empty = ClusterData(
    snapshot: .empty,
    nodes: [],
    pods: [],
    workloads: [],
    namespaces: [],
    networkResources: [],
    configMaps: [],
    secrets: [],
    metrics: .empty,
    issues: []
  )
}

enum ToolAvailability: Equatable, Sendable {
  case checking
  case available(path: String)
  case unavailable

  var isAvailable: Bool {
    if case .available = self { return true }
    return false
  }
}
