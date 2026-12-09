import Foundation

struct AWSProfile: Identifiable, Hashable, Sendable {
  let name: String
  var id: String { name }
}

struct AWSIdentity: Sendable {
  let accountID: String
  let arn: String
}

struct LoadBalancerSummary: Identifiable, Hashable, Sendable {
  let arn: String
  let name: String
  let dnsName: String
  let scheme: String
  let type: String
  let state: String
  let vpcID: String
  let availabilityZones: [String]

  var id: String { arn }
}

struct CertificateSummary: Identifiable, Hashable, Sendable {
  let arn: String
  let domainName: String
  let status: String
  let inUse: Bool
  let notAfter: Date?

  var id: String { arn }
}

struct TargetGroupSummary: Identifiable, Hashable, Sendable {
  let arn: String
  let name: String
  let protocolName: String
  let port: Int
  let targetType: String
  let vpcID: String
  let healthCheckProtocol: String
  let healthCheckPath: String
  let loadBalancerARNs: [String]

  var id: String { arn }
}

struct VPCSummary: Identifiable, Hashable, Sendable {
  let id: String
  let name: String
  let cidrBlock: String
  let state: String
  let isDefault: Bool
}

struct SubnetSummary: Identifiable, Hashable, Sendable {
  let id: String
  let name: String
  let vpcID: String
  let cidrBlock: String
  let availabilityZone: String
  let availableIPs: Int
  let mapsPublicIP: Bool
}

struct SecurityGroupSummary: Identifiable, Hashable, Sendable {
  let id: String
  let name: String
  let groupName: String
  let description: String
  let vpcID: String
  let inboundRules: Int
  let outboundRules: Int
}

struct CloudInventory: Sendable {
  let identity: AWSIdentity
  let region: String
  let loadBalancers: [LoadBalancerSummary]
  let targetGroups: [TargetGroupSummary]
  let certificates: [CertificateSummary]
  let vpcs: [VPCSummary]
  let subnets: [SubnetSummary]
  let securityGroups: [SecurityGroupSummary]
  let issues: [String]
  let updatedAt: Date
}

struct InfrastructureLink: Identifiable, Hashable, Sendable {
  let ingressID: String
  let ingressName: String
  let namespace: String
  let loadBalancerID: String
  let loadBalancerName: String
  let hostname: String

  var id: String { "\(ingressID)|\(loadBalancerID)" }
}
