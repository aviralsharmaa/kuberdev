import Foundation

protocol AWSProviding: Sendable {
  func toolPath() async -> String?
  func profiles() async throws -> [AWSProfile]
  func defaultRegion(profile: String) async -> String?
  func inventory(profile: String, region: String) async throws -> CloudInventory
}

enum AWSClientError: LocalizedError, Sendable {
  case identityUnavailable(String)
  case invalidResponse(String)

  var errorDescription: String? {
    switch self {
    case .identityUnavailable(let message):
      "AWS identity is unavailable: \(message)"
    case .invalidResponse(let name):
      "AWS returned an unreadable \(name) response."
    }
  }
}

final class AWSCLIClient: AWSProviding, @unchecked Sendable {
  private let runner: ProcessRunner

  init(runner: ProcessRunner = ProcessRunner()) {
    self.runner = runner
  }

  func toolPath() async -> String? {
    runner.executablePath(for: "aws", refresh: true)
  }

  func profiles() async throws -> [AWSProfile] {
    let result = try await runner.run(
      tool: "aws",
      arguments: ["configure", "list-profiles", "--no-cli-pager"],
      timeout: 10
    )
    return result.stdoutString
      .split(whereSeparator: \.isNewline)
      .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
      .filter { !$0.isEmpty }
      .map(AWSProfile.init(name:))
      .sorted { lhs, rhs in
        if lhs.name == "default" { return true }
        if rhs.name == "default" { return false }
        return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
      }
  }

  func defaultRegion(profile: String) async -> String? {
    do {
      let result = try await runner.run(
        tool: "aws",
        arguments: ["configure", "get", "region", "--profile", profile],
        timeout: 10
      )
      let region = result.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
      return region.isEmpty ? nil : region
    } catch {
      return nil
    }
  }

  func inventory(profile: String, region: String) async throws -> CloudInventory {
    let base = baseArguments(profile: profile, region: region)
    async let identityPayload = command(
      arguments: base + ["sts", "get-caller-identity", "--output", "json"],
      label: "Caller identity"
    )
    async let loadBalancerPayload = command(
      arguments: base + ["elbv2", "describe-load-balancers", "--output", "json"],
      label: "Load balancers"
    )
    async let targetGroupPayload = command(
      arguments: base + ["elbv2", "describe-target-groups", "--output", "json"],
      label: "Target groups"
    )
    async let certificatePayload = command(
      arguments: base + [
        "acm", "list-certificates", "--certificate-statuses", "ISSUED", "PENDING_VALIDATION",
        "INACTIVE", "EXPIRED", "VALIDATION_TIMED_OUT", "REVOKED", "FAILED", "--output",
        "json",
      ],
      label: "ACM certificates"
    )
    async let vpcPayload = command(
      arguments: base + ["ec2", "describe-vpcs", "--output", "json"],
      label: "VPCs"
    )
    async let subnetPayload = command(
      arguments: base + ["ec2", "describe-subnets", "--output", "json"],
      label: "Subnets"
    )
    async let securityGroupPayload = command(
      arguments: base + ["ec2", "describe-security-groups", "--output", "json"],
      label: "Security groups"
    )

    let payloads = await (
      identity: identityPayload,
      loadBalancers: loadBalancerPayload,
      targetGroups: targetGroupPayload,
      certificates: certificatePayload,
      vpcs: vpcPayload,
      subnets: subnetPayload,
      securityGroups: securityGroupPayload
    )
    guard let identityData = payloads.identity.data else {
      throw AWSClientError.identityUnavailable(payloads.identity.error ?? "Unknown error")
    }
    let decoder = JSONDecoder()
    guard let identityDTO = try? decoder.decode(AWSIdentityDTO.self, from: identityData) else {
      throw AWSClientError.invalidResponse("caller identity")
    }

    let optionalPayloads = [
      payloads.loadBalancers,
      payloads.targetGroups,
      payloads.certificates,
      payloads.vpcs,
      payloads.subnets,
      payloads.securityGroups,
    ]
    var issues = optionalPayloads.compactMap { payload in
      payload.error.map { "\(payload.label): \($0)" }
    }

    let loadBalancerDTOs: [AWSLoadBalancerDTO] = decode(
      payloads.loadBalancers,
      as: AWSLoadBalancersResponse.self,
      value: \.loadBalancers,
      issues: &issues
    )
    let targetGroupDTOs: [AWSTargetGroupDTO] = decode(
      payloads.targetGroups,
      as: AWSTargetGroupsResponse.self,
      value: \.targetGroups,
      issues: &issues
    )
    let certificateDTOs: [AWSCertificateDTO] = decode(
      payloads.certificates,
      as: AWSCertificatesResponse.self,
      value: \.certificateSummaryList,
      issues: &issues
    )
    let vpcDTOs: [AWSVPCDTO] = decode(
      payloads.vpcs,
      as: AWSVPCsResponse.self,
      value: \.vpcs,
      issues: &issues
    )
    let subnetDTOs: [AWSSubnetDTO] = decode(
      payloads.subnets,
      as: AWSSubnetsResponse.self,
      value: \.subnets,
      issues: &issues
    )
    let securityGroupDTOs: [AWSSecurityGroupDTO] = decode(
      payloads.securityGroups,
      as: AWSSecurityGroupsResponse.self,
      value: \.securityGroups,
      issues: &issues
    )

    return CloudInventory(
      identity: AWSIdentity(accountID: identityDTO.account, arn: identityDTO.arn),
      region: region,
      loadBalancers: loadBalancerDTOs.map {
        LoadBalancerSummary(
          arn: $0.arn,
          name: $0.name,
          dnsName: $0.dnsName,
          scheme: $0.scheme,
          type: $0.type,
          state: $0.state?.code ?? "unknown",
          vpcID: $0.vpcID ?? "—",
          availabilityZones: $0.availabilityZones?.map(\.zoneName) ?? []
        )
      }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending },
      targetGroups: targetGroupDTOs.map {
        TargetGroupSummary(
          arn: $0.arn,
          name: $0.name,
          protocolName: $0.protocolName ?? "—",
          port: $0.port ?? 0,
          targetType: $0.targetType ?? "—",
          vpcID: $0.vpcID ?? "—",
          healthCheckProtocol: $0.healthCheckProtocol ?? "—",
          healthCheckPath: $0.healthCheckPath ?? "—",
          loadBalancerARNs: $0.loadBalancerARNs ?? []
        )
      }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending },
      certificates: certificateDTOs.map {
        CertificateSummary(
          arn: $0.arn,
          domainName: $0.domainName,
          status: $0.status ?? "Unknown",
          inUse: $0.inUse ?? false,
          notAfter: Self.parseAWSDate($0.notAfter)
        )
      }.sorted {
        $0.domainName.localizedCaseInsensitiveCompare($1.domainName) == .orderedAscending
      },
      vpcs: vpcDTOs.map {
        VPCSummary(
          id: $0.id,
          name: Self.nameTag($0.tags) ?? $0.id,
          cidrBlock: $0.cidrBlock ?? "—",
          state: $0.state ?? "unknown",
          isDefault: $0.isDefault ?? false
        )
      }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending },
      subnets: subnetDTOs.map {
        SubnetSummary(
          id: $0.id,
          name: Self.nameTag($0.tags) ?? $0.id,
          vpcID: $0.vpcID ?? "—",
          cidrBlock: $0.cidrBlock ?? "—",
          availabilityZone: $0.availabilityZone ?? "—",
          availableIPs: $0.availableIPs ?? 0,
          mapsPublicIP: $0.mapsPublicIP ?? false
        )
      }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending },
      securityGroups: securityGroupDTOs.map {
        SecurityGroupSummary(
          id: $0.id,
          name: Self.nameTag($0.tags) ?? $0.groupName,
          groupName: $0.groupName,
          description: $0.description ?? "—",
          vpcID: $0.vpcID ?? "—",
          inboundRules: $0.inboundRules?.count ?? 0,
          outboundRules: $0.outboundRules?.count ?? 0
        )
      }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending },
      issues: issues,
      updatedAt: .now
    )
  }

  private func baseArguments(profile: String, region: String) -> [String] {
    ["--profile", profile, "--region", region, "--no-cli-pager"]
  }

  private func command(arguments: [String], label: String) async -> CommandPayload {
    do {
      let result = try await runner.run(tool: "aws", arguments: arguments, timeout: 35)
      return CommandPayload(label: label, data: result.stdout, error: nil)
    } catch {
      return CommandPayload(label: label, data: nil, error: error.localizedDescription)
    }
  }

  private func decode<Response: Decodable, Element>(
    _ payload: CommandPayload,
    as type: Response.Type,
    value: KeyPath<Response, [Element]>,
    issues: inout [String]
  ) -> [Element] {
    guard let data = payload.data else { return [] }
    guard let response = try? JSONDecoder().decode(type, from: data) else {
      issues.append("\(payload.label): AWS returned an unreadable response.")
      return []
    }
    return response[keyPath: value]
  }

  private static func nameTag(_ tags: [AWSTagDTO]?) -> String? {
    tags?.first(where: { $0.key == "Name" })?.value
  }

  private static func parseAWSDate(_ value: String?) -> Date? {
    guard let value else { return nil }
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    if let date = formatter.date(from: value) { return date }
    formatter.formatOptions = [.withInternetDateTime]
    return formatter.date(from: value)
  }
}
