import Foundation

struct AWSIdentityDTO: Decodable, Sendable {
  let account: String
  let arn: String

  enum CodingKeys: String, CodingKey {
    case account = "Account"
    case arn = "Arn"
  }
}

struct AWSLoadBalancersResponse: Decodable, Sendable {
  let loadBalancers: [AWSLoadBalancerDTO]

  enum CodingKeys: String, CodingKey {
    case loadBalancers = "LoadBalancers"
  }
}

struct AWSLoadBalancerDTO: Decodable, Sendable {
  let arn: String
  let name: String
  let dnsName: String
  let scheme: String
  let type: String
  let state: State?
  let vpcID: String?
  let availabilityZones: [AvailabilityZone]?

  enum CodingKeys: String, CodingKey {
    case arn = "LoadBalancerArn"
    case name = "LoadBalancerName"
    case dnsName = "DNSName"
    case scheme = "Scheme"
    case type = "Type"
    case state = "State"
    case vpcID = "VpcId"
    case availabilityZones = "AvailabilityZones"
  }

  struct State: Decodable, Sendable {
    let code: String

    enum CodingKeys: String, CodingKey {
      case code = "Code"
    }
  }

  struct AvailabilityZone: Decodable, Sendable {
    let zoneName: String

    enum CodingKeys: String, CodingKey {
      case zoneName = "ZoneName"
    }
  }
}

struct AWSTargetGroupsResponse: Decodable, Sendable {
  let targetGroups: [AWSTargetGroupDTO]

  enum CodingKeys: String, CodingKey {
    case targetGroups = "TargetGroups"
  }
}

struct AWSTargetGroupDTO: Decodable, Sendable {
  let arn: String
  let name: String
  let protocolName: String?
  let port: Int?
  let targetType: String?
  let vpcID: String?
  let healthCheckProtocol: String?
  let healthCheckPath: String?
  let loadBalancerARNs: [String]?

  enum CodingKeys: String, CodingKey {
    case arn = "TargetGroupArn"
    case name = "TargetGroupName"
    case protocolName = "Protocol"
    case port = "Port"
    case targetType = "TargetType"
    case vpcID = "VpcId"
    case healthCheckProtocol = "HealthCheckProtocol"
    case healthCheckPath = "HealthCheckPath"
    case loadBalancerARNs = "LoadBalancerArns"
  }
}

struct AWSCertificatesResponse: Decodable, Sendable {
  let certificateSummaryList: [AWSCertificateDTO]

  enum CodingKeys: String, CodingKey {
    case certificateSummaryList = "CertificateSummaryList"
  }
}

struct AWSCertificateDTO: Decodable, Sendable {
  let arn: String
  let domainName: String
  let status: String?
  let inUse: Bool?
  let notAfter: String?

  enum CodingKeys: String, CodingKey {
    case arn = "CertificateArn"
    case domainName = "DomainName"
    case status = "Status"
    case inUse = "InUse"
    case notAfter = "NotAfter"
  }
}

struct AWSTagDTO: Decodable, Sendable {
  let key: String?
  let value: String?

  enum CodingKeys: String, CodingKey {
    case key = "Key"
    case value = "Value"
  }
}

struct AWSVPCsResponse: Decodable, Sendable {
  let vpcs: [AWSVPCDTO]

  enum CodingKeys: String, CodingKey {
    case vpcs = "Vpcs"
  }
}

struct AWSVPCDTO: Decodable, Sendable {
  let id: String
  let cidrBlock: String?
  let state: String?
  let isDefault: Bool?
  let tags: [AWSTagDTO]?

  enum CodingKeys: String, CodingKey {
    case id = "VpcId"
    case cidrBlock = "CidrBlock"
    case state = "State"
    case isDefault = "IsDefault"
    case tags = "Tags"
  }
}

struct AWSSubnetsResponse: Decodable, Sendable {
  let subnets: [AWSSubnetDTO]

  enum CodingKeys: String, CodingKey {
    case subnets = "Subnets"
  }
}

struct AWSSubnetDTO: Decodable, Sendable {
  let id: String
  let vpcID: String?
  let cidrBlock: String?
  let availabilityZone: String?
  let availableIPs: Int?
  let mapsPublicIP: Bool?
  let tags: [AWSTagDTO]?

  enum CodingKeys: String, CodingKey {
    case id = "SubnetId"
    case vpcID = "VpcId"
    case cidrBlock = "CidrBlock"
    case availabilityZone = "AvailabilityZone"
    case availableIPs = "AvailableIpAddressCount"
    case mapsPublicIP = "MapPublicIpOnLaunch"
    case tags = "Tags"
  }
}

struct AWSSecurityGroupsResponse: Decodable, Sendable {
  let securityGroups: [AWSSecurityGroupDTO]

  enum CodingKeys: String, CodingKey {
    case securityGroups = "SecurityGroups"
  }
}

struct AWSSecurityGroupDTO: Decodable, Sendable {
  let id: String
  let groupName: String
  let description: String?
  let vpcID: String?
  let inboundRules: [AWSRuleDTO]?
  let outboundRules: [AWSRuleDTO]?
  let tags: [AWSTagDTO]?

  enum CodingKeys: String, CodingKey {
    case id = "GroupId"
    case groupName = "GroupName"
    case description = "Description"
    case vpcID = "VpcId"
    case inboundRules = "IpPermissions"
    case outboundRules = "IpPermissionsEgress"
    case tags = "Tags"
  }
}

struct AWSRuleDTO: Decodable, Sendable {}
