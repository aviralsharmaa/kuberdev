import Combine
import Foundation

@MainActor
final class AppModel: ObservableObject {
  @Published var selectedSection: AppSection? = .overview
  @Published private(set) var contexts: [ClusterContext] = []
  @Published var selectedContextID: String?
  @Published private(set) var clusterData: ClusterData?
  @Published private(set) var isLoadingCluster = false
  @Published private(set) var clusterError: String?
  @Published var kubernetesResourceFocus: KubernetesResourceFocus?
  @Published private(set) var kubectlAvailability: ToolAvailability = .checking

  @Published private(set) var awsProfiles: [AWSProfile] = []
  @Published var selectedAWSProfileID: String?
  @Published var awsRegion = "us-east-1"
  @Published private(set) var cloudInventory: CloudInventory?
  @Published private(set) var isLoadingCloud = false
  @Published private(set) var cloudError: String?
  @Published private(set) var awsAvailability: ToolAvailability = .checking

  private let kubernetes: any KubernetesProviding
  private let aws: any AWSProviding
  private var hasBootstrapped = false
  private var isRefreshingTooling = false

  init(
    kubernetes: any KubernetesProviding = KubectlClient(),
    aws: any AWSProviding = AWSCLIClient()
  ) {
    self.kubernetes = kubernetes
    self.aws = aws
  }

  var selectedContext: ClusterContext? {
    contexts.first { $0.id == selectedContextID }
  }

  var infrastructureLinks: [InfrastructureLink] {
    guard let inventory = cloudInventory, let networkResources = clusterData?.networkResources
    else {
      return []
    }
    return
      networkResources
      .filter { $0.kind == "Ingress" && $0.endpoint != "—" }
      .flatMap { ingress in
        inventory.loadBalancers.compactMap { loadBalancer in
          guard normalizeHostname(ingress.endpoint) == normalizeHostname(loadBalancer.dnsName)
          else { return nil }
          return InfrastructureLink(
            ingressID: ingress.id,
            ingressName: ingress.name,
            namespace: ingress.namespace,
            loadBalancerID: loadBalancer.id,
            loadBalancerName: loadBalancer.name,
            hostname: loadBalancer.dnsName
          )
        }
      }
  }

  func bootstrap() async {
    guard !hasBootstrapped else { return }
    hasBootstrapped = true
    await refreshToolingAndData()
  }

  func refreshToolingAndData() async {
    guard !isRefreshingTooling else { return }
    isRefreshingTooling = true
    defer { isRefreshingTooling = false }

    kubectlAvailability = .checking
    awsAvailability = .checking
    async let kubectlPath = kubernetes.toolPath()
    async let awsPath = aws.toolPath()
    let paths = await (kubectl: kubectlPath, aws: awsPath)
    kubectlAvailability = paths.kubectl.map(ToolAvailability.available(path:)) ?? .unavailable
    awsAvailability = paths.aws.map(ToolAvailability.available(path:)) ?? .unavailable

    async let contextLoad: Void = loadContexts()
    async let profileLoad: Void = loadAWSProfiles()
    _ = await (contextLoad, profileLoad)
  }

  func loadContexts() async {
    guard kubectlAvailability.isAvailable else {
      contexts = []
      clusterData = nil
      clusterError = "Cluster could not locate kubectl in standard macOS install locations."
      return
    }
    do {
      let loadedContexts = try await kubernetes.contexts()
      contexts = loadedContexts
      if let selectedContextID,
        loadedContexts.contains(where: { $0.id == selectedContextID })
      {
        // Keep the current selection.
      } else {
        selectedContextID = loadedContexts.first(where: \.isCurrent)?.id ?? loadedContexts.first?.id
      }
      await refreshCluster()
    } catch {
      contexts = []
      clusterData = nil
      clusterError = error.localizedDescription
    }
  }

  func selectContext(_ contextID: String) async {
    guard contextID != selectedContextID else { return }
    selectedContextID = contextID
    clusterData = nil
    clusterError = nil
    await refreshCluster()
  }

  func refreshCluster() async {
    guard let contextID = selectedContextID else {
      clusterData = nil
      return
    }
    isLoadingCluster = true
    clusterError = nil
    let data = await kubernetes.clusterData(context: contextID)
    clusterData = data
    if data.snapshot.kubernetesVersion == "Unavailable" && !data.issues.isEmpty {
      clusterError = "Cluster returned partial data. Review the access issues below."
    }
    isLoadingCluster = false
  }

  func navigateToResource(for alert: ResourceAlert) {
    let tab = alert.id.hasPrefix("node-") ? "nodes" : "pods"
    selectedSection = .kubernetes
    kubernetesResourceFocus = KubernetesResourceFocus(
      id: UUID(), tab: tab, namespace: alert.namespace, resource: alert.resource)
  }

  func consumeKubernetesResourceFocus() {
    kubernetesResourceFocus = nil
  }

  func loadAWSProfiles() async {
    guard awsAvailability.isAvailable else {
      awsProfiles = []
      cloudInventory = nil
      cloudError = "Cluster could not locate AWS CLI in standard macOS install locations."
      return
    }
    do {
      let profiles = try await aws.profiles()
      awsProfiles = profiles
      if selectedAWSProfileID == nil || !profiles.contains(where: { $0.id == selectedAWSProfileID })
      {
        selectedAWSProfileID = profiles.first?.id
      }
      if let profile = selectedAWSProfileID,
        let defaultRegion = await aws.defaultRegion(profile: profile)
      {
        awsRegion = defaultRegion
      }
    } catch {
      awsProfiles = []
      cloudError = error.localizedDescription
    }
  }

  func selectAWSProfile(_ profileID: String) async {
    selectedAWSProfileID = profileID
    cloudInventory = nil
    cloudError = nil
    if let defaultRegion = await aws.defaultRegion(profile: profileID) {
      awsRegion = defaultRegion
    }
  }

  func refreshCloud() async {
    guard let profile = selectedAWSProfileID else {
      cloudInventory = nil
      cloudError = "Select an AWS profile first."
      return
    }
    let region = awsRegion.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !region.isEmpty else {
      cloudError = "Enter an AWS region."
      return
    }

    isLoadingCloud = true
    cloudError = nil
    do {
      cloudInventory = try await aws.inventory(profile: profile, region: region)
    } catch {
      cloudInventory = nil
      cloudError = error.localizedDescription
    }
    isLoadingCloud = false
  }

  private func normalizeHostname(_ hostname: String) -> String {
    hostname.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
  }
}
