import SwiftUI

enum AWSResourceTab: String, CaseIterable, Identifiable {
  case overview
  case loadBalancers
  case targetGroups
  case certificates
  case vpcs
  case subnets
  case securityGroups

  var id: String { rawValue }

  var title: String {
    switch self {
    case .overview: "Overview"
    case .loadBalancers: "ALB / NLB"
    case .targetGroups: "Target Groups"
    case .certificates: "ACM"
    case .vpcs: "VPCs"
    case .subnets: "Subnets"
    case .securityGroups: "Security Groups"
    }
  }

  var systemImage: String {
    switch self {
    case .overview: "square.grid.2x2"
    case .loadBalancers: "arrow.triangle.branch"
    case .targetGroups: "scope"
    case .certificates: "checkmark.seal"
    case .vpcs: "network"
    case .subnets: "square.split.2x2"
    case .securityGroups: "lock.shield"
    }
  }
}

struct CloudView: View {
  @EnvironmentObject private var model: AppModel
  @State private var selectedTab: AWSResourceTab = .overview
  @State private var searchText = ""
  @State private var selectedLoadBalancerID: String?
  @State private var selectedTargetGroupID: String?
  @State private var selectedCertificateID: String?
  @State private var selectedVPCID: String?
  @State private var selectedSubnetID: String?
  @State private var selectedSecurityGroupID: String?

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      header

      if !model.awsAvailability.isAvailable {
        ClusterEmptyState(
          title: "AWS CLI was not found",
          message: "Cluster checks standard macOS install locations automatically.",
          systemImage: "cloud.slash"
        )
        .clusterPanel()
      } else if model.awsProfiles.isEmpty {
        ClusterEmptyState(
          title: "No AWS profiles",
          message:
            "Configure an AWS profile or IAM Identity Center session. Cluster will detect it automatically.",
          systemImage: "person.crop.circle.badge.questionmark"
        )
        .clusterPanel()
      } else if model.isLoadingCloud {
        ProgressView("Reading AWS infrastructure…")
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else if let inventory = model.cloudInventory {
        tabPicker(inventory)
        if selectedTab == .overview {
          overview(inventory)
        } else {
          HSplitView {
            table(for: inventory)
              .frame(minWidth: 610, maxWidth: .infinity, maxHeight: .infinity)
            detail(for: inventory)
              .frame(minWidth: 280, idealWidth: 330, maxWidth: 390, maxHeight: .infinity)
          }
          .clusterPanel(padding: 0)
        }
      } else {
        connectionPrompt
      }
    }
    .padding(ClusterTheme.contentPadding)
    .background(ClusterTheme.canvas)
  }

  private var header: some View {
    HStack(alignment: .bottom, spacing: 12) {
      SectionTitle(
        title: "AWS infrastructure",
        subtitle: "Load balancing, certificates, networking, and Kubernetes links"
      )
      Spacer()
      if model.cloudInventory != nil && selectedTab != .overview {
        TextField("Filter current tab", text: $searchText)
          .textFieldStyle(.roundedBorder)
          .frame(width: 190)
      }
      if !model.awsProfiles.isEmpty {
        Picker("Profile", selection: profileSelection) {
          ForEach(model.awsProfiles) { profile in
            Text(profile.name).tag(Optional(profile.id))
          }
        }
        .frame(width: 170)

        TextField("Region", text: $model.awsRegion)
          .textFieldStyle(.roundedBorder)
          .frame(width: 125)
          .onSubmit { Task { await model.refreshCloud() } }

        Button {
          Task { await model.refreshCloud() }
        } label: {
          Label("Load", systemImage: "arrow.clockwise")
        }
        .buttonStyle(.borderedProminent)
      }
    }
  }

  private func tabPicker(_ inventory: CloudInventory) -> some View {
    Picker("AWS resource type", selection: $selectedTab) {
      ForEach(AWSResourceTab.allCases) { tab in
        Text("\(tab.title)  \(count(for: tab, inventory: inventory))").tag(tab)
      }
    }
    .pickerStyle(.segmented)
    .labelsHidden()
  }

  private var connectionPrompt: some View {
    VStack(alignment: .leading, spacing: 16) {
      VStack(alignment: .leading, spacing: 14) {
        HStack(spacing: 12) {
          Image(systemName: "lock.shield")
            .font(.system(size: 24, weight: .light))
            .foregroundStyle(ClusterTheme.accent)
          VStack(alignment: .leading, spacing: 3) {
            Text("Use existing AWS credentials")
              .font(.system(size: 15, weight: .semibold))
              .foregroundStyle(ClusterTheme.primaryText)
            Text(
              "Cluster never asks for or stores access keys. AWS CLI resolves your profile and SSO session."
            )
            .font(.system(size: 12))
            .foregroundStyle(ClusterTheme.secondaryText)
          }
        }
        Divider().overlay(ClusterTheme.border)
        Text("Select a profile and region, then load the read-only infrastructure inventory.")
          .font(.system(size: 12))
          .foregroundStyle(ClusterTheme.secondaryText)
      }
      .frame(maxWidth: 650, alignment: .leading)
      .clusterPanel()
      Spacer()
    }
  }

  private func overview(_ inventory: CloudInventory) -> some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 16) {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 190), spacing: 12)], spacing: 12) {
          MetricCard(
            title: "Account",
            value: inventory.identity.accountID,
            detail: inventory.region,
            systemImage: "person.badge.key"
          )
          MetricCard(
            title: "Load balancers",
            value: "\(inventory.loadBalancers.count)",
            detail: "ALB, NLB, GWLB",
            systemImage: "arrow.triangle.branch"
          )
          MetricCard(
            title: "Target groups",
            value: "\(inventory.targetGroups.count)",
            detail: "ELBv2 routing targets",
            systemImage: "scope"
          )
          MetricCard(
            title: "Certificates",
            value: "\(inventory.certificates.count)",
            detail: "ACM",
            systemImage: "checkmark.seal"
          )
          MetricCard(
            title: "VPCs / Subnets",
            value: "\(inventory.vpcs.count) / \(inventory.subnets.count)",
            detail: "Regional networking",
            systemImage: "network"
          )
          MetricCard(
            title: "Security groups",
            value: "\(inventory.securityGroups.count)",
            detail: "Network policy boundaries",
            systemImage: "lock.shield"
          )
          MetricCard(
            title: "Kubernetes links",
            value: "\(model.infrastructureLinks.count)",
            detail: "Ingress to load balancer",
            systemImage: "link"
          )
        }

        if let error = model.cloudError { IssueBanner(message: error) }
        ForEach(inventory.issues, id: \.self) { IssueBanner(message: $0) }
        if !model.infrastructureLinks.isEmpty { linkedInfrastructure }
      }
    }
  }

  @ViewBuilder
  private func table(for inventory: CloudInventory) -> some View {
    switch selectedTab {
    case .overview:
      EmptyView()
    case .loadBalancers:
      Table(filteredLoadBalancers(inventory.loadBalancers), selection: $selectedLoadBalancerID) {
        TableColumn("Name", value: \.name)
        TableColumn("Type", value: \.type).width(80)
        TableColumn("Scheme", value: \.scheme).width(105)
        TableColumn("State") { item in
          StatusPill(
            label: item.state,
            color: item.state == "active" ? ClusterTheme.success : ClusterTheme.warning)
        }
        .width(85)
        TableColumn("DNS name", value: \.dnsName)
        TableColumn("VPC", value: \.vpcID).width(115)
      }
    case .targetGroups:
      Table(filteredTargetGroups(inventory.targetGroups), selection: $selectedTargetGroupID) {
        TableColumn("Name", value: \.name)
        TableColumn("Protocol", value: \.protocolName).width(80)
        TableColumn("Port") { item in Text("\(item.port)").monospacedDigit() }.width(55)
        TableColumn("Target type", value: \.targetType).width(90)
        TableColumn("Health check") { item in
          Text("\(item.healthCheckProtocol) \(item.healthCheckPath)")
        }
        TableColumn("VPC", value: \.vpcID).width(115)
      }
    case .certificates:
      Table(filteredCertificates(inventory.certificates), selection: $selectedCertificateID) {
        TableColumn("Domain", value: \.domainName)
        TableColumn("Status") { item in
          StatusPill(
            label: item.status,
            color: item.status == "ISSUED" ? ClusterTheme.success : ClusterTheme.warning)
        }
        .width(115)
        TableColumn("In use") { item in
          Image(systemName: item.inUse ? "checkmark.circle.fill" : "circle")
            .foregroundStyle(item.inUse ? ClusterTheme.success : ClusterTheme.mutedText)
        }
        .width(65)
        TableColumn("Expires") { item in dateText(item.notAfter) }.width(120)
      }
    case .vpcs:
      Table(filteredVPCs(inventory.vpcs), selection: $selectedVPCID) {
        TableColumn("Name", value: \.name)
        TableColumn("VPC ID", value: \.id)
        TableColumn("CIDR", value: \.cidrBlock)
        TableColumn("State", value: \.state).width(80)
        TableColumn("Default") { item in
          Image(systemName: item.isDefault ? "checkmark.circle.fill" : "circle")
        }.width(65)
      }
    case .subnets:
      Table(filteredSubnets(inventory.subnets), selection: $selectedSubnetID) {
        TableColumn("Name", value: \.name)
        TableColumn("Subnet ID", value: \.id)
        TableColumn("VPC", value: \.vpcID)
        TableColumn("CIDR", value: \.cidrBlock)
        TableColumn("AZ", value: \.availabilityZone).width(95)
        TableColumn("Free IPs") { item in Text("\(item.availableIPs)").monospacedDigit() }.width(70)
      }
    case .securityGroups:
      Table(filteredSecurityGroups(inventory.securityGroups), selection: $selectedSecurityGroupID) {
        TableColumn("Name", value: \.name)
        TableColumn("Group ID", value: \.id)
        TableColumn("VPC", value: \.vpcID)
        TableColumn("Inbound") { item in Text("\(item.inboundRules)").monospacedDigit() }.width(70)
        TableColumn("Outbound") { item in Text("\(item.outboundRules)").monospacedDigit() }.width(
          75)
      }
    }
  }

  @ViewBuilder
  private func detail(for inventory: CloudInventory) -> some View {
    switch selectedTab {
    case .overview:
      EmptyView()
    case .loadBalancers:
      if let item = inventory.loadBalancers.first(where: { $0.id == selectedLoadBalancerID }) {
        ResourceContextPanel(
          title: item.name,
          kind: item.type.uppercased(),
          status: item.state,
          statusColor: item.state == "active" ? ClusterTheme.success : ClusterTheme.warning,
          rows: [
            ("Scheme", item.scheme), ("DNS name", item.dnsName), ("VPC", item.vpcID),
            ("Availability Zones", item.availabilityZones.joined(separator: ", ")),
            ("ARN", item.arn),
          ]
        )
      } else {
        selectionPrompt(.loadBalancers)
      }
    case .targetGroups:
      if let item = inventory.targetGroups.first(where: { $0.id == selectedTargetGroupID }) {
        ResourceContextPanel(
          title: item.name,
          kind: "Target Group",
          status: "\(item.protocolName):\(item.port)",
          statusColor: ClusterTheme.accent,
          rows: [
            ("Target type", item.targetType), ("VPC", item.vpcID),
            ("Health check", "\(item.healthCheckProtocol) \(item.healthCheckPath)"),
            ("Load balancers", "\(item.loadBalancerARNs.count)"), ("ARN", item.arn),
          ]
        )
      } else {
        selectionPrompt(.targetGroups)
      }
    case .certificates:
      if let item = inventory.certificates.first(where: { $0.id == selectedCertificateID }) {
        ResourceContextPanel(
          title: item.domainName,
          kind: "ACM Certificate",
          status: item.status,
          statusColor: item.status == "ISSUED" ? ClusterTheme.success : ClusterTheme.warning,
          rows: [
            ("In use", item.inUse ? "Yes" : "No"),
            ("Expires", formattedDate(item.notAfter)), ("ARN", item.arn),
          ]
        )
      } else {
        selectionPrompt(.certificates)
      }
    case .vpcs:
      if let item = inventory.vpcs.first(where: { $0.id == selectedVPCID }) {
        ResourceContextPanel(
          title: item.name,
          kind: "VPC",
          status: item.state,
          statusColor: item.state == "available" ? ClusterTheme.success : ClusterTheme.warning,
          rows: [
            ("VPC ID", item.id), ("CIDR", item.cidrBlock),
            ("Default", item.isDefault ? "Yes" : "No"),
          ]
        )
      } else {
        selectionPrompt(.vpcs)
      }
    case .subnets:
      if let item = inventory.subnets.first(where: { $0.id == selectedSubnetID }) {
        ResourceContextPanel(
          title: item.name,
          kind: "Subnet",
          status: item.mapsPublicIP ? "Public IP mapping" : "Private",
          statusColor: item.mapsPublicIP ? ClusterTheme.warning : ClusterTheme.accent,
          rows: [
            ("Subnet ID", item.id), ("VPC", item.vpcID), ("CIDR", item.cidrBlock),
            ("Availability Zone", item.availabilityZone), ("Available IPs", "\(item.availableIPs)"),
          ]
        )
      } else {
        selectionPrompt(.subnets)
      }
    case .securityGroups:
      if let item = inventory.securityGroups.first(where: { $0.id == selectedSecurityGroupID }) {
        ResourceContextPanel(
          title: item.name,
          kind: "Security Group",
          status: "\(item.inboundRules) inbound rules",
          statusColor: ClusterTheme.accent,
          rows: [
            ("Group ID", item.id), ("Group name", item.groupName), ("VPC", item.vpcID),
            ("Inbound rules", "\(item.inboundRules)"), ("Outbound rules", "\(item.outboundRules)"),
            ("Description", item.description),
          ]
        )
      } else {
        selectionPrompt(.securityGroups)
      }
    }
  }

  private var linkedInfrastructure: some View {
    VStack(alignment: .leading, spacing: 10) {
      SectionTitle(
        title: "Ingress to ALB links", subtitle: "Matched by Kubernetes Ingress status hostname")
      ForEach(model.infrastructureLinks) { link in
        HStack(spacing: 10) {
          Image(systemName: "point.3.connected.trianglepath.dotted").foregroundStyle(
            ClusterTheme.accent)
          Text("\(link.namespace)/\(link.ingressName)")
          Image(systemName: "arrow.right").foregroundStyle(ClusterTheme.mutedText)
          Text(link.loadBalancerName)
          Spacer()
          Text(link.hostname)
            .font(.system(size: 10.5, design: .monospaced))
            .foregroundStyle(ClusterTheme.secondaryText)
            .textSelection(.enabled)
        }
        .font(.system(size: 12, weight: .medium))
      }
    }
    .clusterPanel()
  }

  private func selectionPrompt(_ tab: AWSResourceTab) -> some View {
    ClusterEmptyState(
      title: "Select a resource",
      message: "Click a row in \(tab.title) to see its infrastructure context.",
      systemImage: tab.systemImage
    )
  }

  private func count(for tab: AWSResourceTab, inventory: CloudInventory) -> Int {
    switch tab {
    case .overview:
      inventory.loadBalancers.count + inventory.targetGroups.count + inventory.certificates.count
    case .loadBalancers: inventory.loadBalancers.count
    case .targetGroups: inventory.targetGroups.count
    case .certificates: inventory.certificates.count
    case .vpcs: inventory.vpcs.count
    case .subnets: inventory.subnets.count
    case .securityGroups: inventory.securityGroups.count
    }
  }

  private func matches(_ values: String...) -> Bool {
    let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    return query.isEmpty || values.contains { $0.localizedCaseInsensitiveContains(query) }
  }

  private func filteredLoadBalancers(_ items: [LoadBalancerSummary]) -> [LoadBalancerSummary] {
    items.filter { matches($0.name, $0.dnsName, $0.type, $0.scheme, $0.vpcID) }
  }

  private func filteredTargetGroups(_ items: [TargetGroupSummary]) -> [TargetGroupSummary] {
    items.filter { matches($0.name, $0.protocolName, $0.targetType, $0.vpcID) }
  }

  private func filteredCertificates(_ items: [CertificateSummary]) -> [CertificateSummary] {
    items.filter { matches($0.domainName, $0.status, $0.arn) }
  }

  private func filteredVPCs(_ items: [VPCSummary]) -> [VPCSummary] {
    items.filter { matches($0.name, $0.id, $0.cidrBlock) }
  }

  private func filteredSubnets(_ items: [SubnetSummary]) -> [SubnetSummary] {
    items.filter { matches($0.name, $0.id, $0.vpcID, $0.cidrBlock, $0.availabilityZone) }
  }

  private func filteredSecurityGroups(_ items: [SecurityGroupSummary]) -> [SecurityGroupSummary] {
    items.filter { matches($0.name, $0.id, $0.groupName, $0.vpcID, $0.description) }
  }

  private func dateText(_ date: Date?) -> some View {
    Text(formattedDate(date)).monospacedDigit()
  }

  private func formattedDate(_ date: Date?) -> String {
    date?.formatted(date: .abbreviated, time: .shortened) ?? "—"
  }

  private var profileSelection: Binding<String?> {
    Binding(
      get: { model.selectedAWSProfileID },
      set: { profileID in
        guard let profileID else { return }
        Task { await model.selectAWSProfile(profileID) }
      }
    )
  }
}
