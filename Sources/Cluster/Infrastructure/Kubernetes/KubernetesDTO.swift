import Foundation

struct KubernetesList<Item: Decodable & Sendable>: Decodable, Sendable {
  let items: [Item]
}

struct KubeconfigView: Decodable, Sendable {
  let currentContext: String?
  let contexts: [NamedContext]
  let clusters: [NamedCluster]

  enum CodingKeys: String, CodingKey {
    case currentContext = "current-context"
    case contexts
    case clusters
  }

  struct NamedContext: Decodable, Sendable {
    let name: String
    let context: ContextDetails
  }

  struct ContextDetails: Decodable, Sendable {
    let cluster: String
    let user: String
    let namespace: String?
  }

  struct NamedCluster: Decodable, Sendable {
    let name: String
    let cluster: ClusterDetails
  }

  struct ClusterDetails: Decodable, Sendable {
    let server: String?
  }
}

struct KubernetesVersionInfo: Decodable, Sendable {
  let gitVersion: String?
}

struct KubernetesMetadata: Decodable, Sendable {
  let name: String
  let namespace: String?
  let uid: String?
  let creationTimestamp: String?
  let annotations: [String: String]?
  let labels: [String: String]?
  let ownerReferences: [KubernetesOwnerReference]?
}

struct KubernetesOwnerReference: Decodable, Sendable {
  let kind: String
  let name: String
}

struct KubernetesNode: Decodable, Sendable {
  let metadata: KubernetesMetadata
  let spec: Spec?
  let status: Status?

  struct Spec: Decodable, Sendable {
    let providerID: String?
  }

  struct Status: Decodable, Sendable {
    let conditions: [Condition]?
    let nodeInfo: NodeInfo?
    let addresses: [Address]?
  }

  struct Condition: Decodable, Sendable {
    let type: String
    let status: String
  }

  struct NodeInfo: Decodable, Sendable {
    let kubeletVersion: String?
    let osImage: String?
    let architecture: String?
  }

  struct Address: Decodable, Sendable {
    let type: String
    let address: String
  }
}

struct KubernetesPod: Decodable, Sendable {
  let metadata: KubernetesMetadata
  let spec: Spec?
  let status: Status?

  struct Spec: Decodable, Sendable {
    let nodeName: String?
    let containers: [Container]?
  }

  struct Container: Decodable, Sendable {
    let name: String
    let resources: Resources?
  }

  struct Resources: Decodable, Sendable {
    let requests: [String: String]?
    let limits: [String: String]?
  }

  struct Status: Decodable, Sendable {
    let phase: String?
    let podIP: String?
    let containerStatuses: [ContainerStatus]?
  }

  struct ContainerStatus: Decodable, Sendable {
    let name: String
    let ready: Bool
    let restartCount: Int
    let state: ContainerState?
    let lastState: ContainerState?
  }

  struct ContainerState: Decodable, Sendable {
    let terminated: TerminatedState?
  }

  struct TerminatedState: Decodable, Sendable {
    let reason: String?
    let exitCode: Int?
  }
}

struct KubernetesNamespace: Decodable, Sendable {
  let metadata: KubernetesMetadata
  let status: Status?

  struct Status: Decodable, Sendable {
    let phase: String?
  }
}

struct KubernetesEvent: Decodable, Sendable {
  let metadata: KubernetesMetadata
  let type: String?
}

struct KubernetesWorkload: Decodable, Sendable {
  let kind: String?
  let metadata: KubernetesMetadata
  let spec: Spec?
  let status: Status?

  struct Spec: Decodable, Sendable {
    let replicas: Int?
    let completions: Int?
    let suspend: Bool?
  }

  struct Status: Decodable, Sendable {
    let replicas: Int?
    let readyReplicas: Int?
    let availableReplicas: Int?
    let currentReplicas: Int?
    let desiredNumberScheduled: Int?
    let numberReady: Int?
    let numberAvailable: Int?
    let succeeded: Int?
    let active: Int?
    let failed: Int?
  }

  var desired: Int {
    if kind == "Job" { return spec?.completions ?? 1 }
    if kind == "CronJob" { return 1 }
    return spec?.replicas ?? status?.desiredNumberScheduled ?? status?.replicas
      ?? status?.currentReplicas ?? 0
  }

  var ready: Int {
    if kind == "Job" { return status?.succeeded ?? 0 }
    if kind == "CronJob" { return status?.active ?? 0 }
    return status?.numberReady ?? status?.readyReplicas ?? status?.availableReplicas ?? 0
  }
}

struct KubernetesNetworkResource: Decodable, Sendable {
  let kind: String?
  let metadata: KubernetesMetadata
  let spec: Spec?
  let status: Status?

  struct Spec: Decodable, Sendable {
    let type: String?
    let clusterIP: String?
    let selector: [String: String]?
    let ports: [Port]?
    let rules: [Rule]?
  }

  struct Port: Decodable, Sendable {
    let name: String?
    let protocolName: String?
    let port: Int?

    enum CodingKeys: String, CodingKey {
      case name
      case protocolName = "protocol"
      case port
    }
  }

  struct Rule: Decodable, Sendable {
    let host: String?
  }

  struct Status: Decodable, Sendable {
    let loadBalancer: LoadBalancerStatus?
  }

  struct LoadBalancerStatus: Decodable, Sendable {
    let ingress: [IngressAddress]?
  }

  struct IngressAddress: Decodable, Sendable {
    let hostname: String?
    let ip: String?
  }
}
