import Darwin
import Foundation

@main
struct NativeChecks {
  private static var failures = 0

  static func main() async {
    checkKubernetesContexts()
    checkKubernetesInventory()
    checkAWSInventoryDecoding()
    checkFinderPathToolDiscovery()
    checkEmbeddedTerminalCommandParsing()
    await checkEmbeddedTerminalExecution()
    await checkTerminalTabs()
    await checkProcessArguments()

    if failures > 0 {
      fputs("\n\(failures) native check(s) failed.\n", stderr)
      exit(1)
    }
    print("\nAll native Cluster checks passed.")
  }

  private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
    if condition() {
      print("✓ \(message)")
    } else {
      failures += 1
      fputs("✗ \(message)\n", stderr)
    }
  }

  private static func checkKubernetesContexts() {
    let data = Data(
      #"""
      {
        "current-context": "production",
        "contexts": [
          {"name":"staging","context":{"cluster":"staging-cluster","user":"staging-user"}},
          {"name":"production","context":{"cluster":"prod-cluster","user":"prod-user","namespace":"apps"}}
        ],
        "clusters": [
          {"name":"staging-cluster","cluster":{"server":"https://staging.example"}},
          {"name":"prod-cluster","cluster":{"server":"https://prod.example"}}
        ]
      }
      """#.utf8
    )
    do {
      let contexts = try KubectlClient.decodeContexts(data)
      expect(contexts.map(\.name) == ["production", "staging"], "current context is prioritized")
      expect(contexts.first?.server == "https://prod.example", "context resolves its API server")
    } catch {
      failures += 1
      fputs("✗ kubeconfig decoding failed: \(error)\n", stderr)
    }
  }

  private static func checkKubernetesInventory() {
    let data = KubectlClient.buildClusterData(
      version: payload("Version", #"{"gitVersion":"v1.32.2"}"#),
      nodes: payload(
        "Nodes",
        #"{"items":[{"metadata":{"name":"node-a"},"status":{"conditions":[{"type":"Ready","status":"True"}]}},{"metadata":{"name":"node-b"},"status":{"conditions":[{"type":"Ready","status":"False"}]}}]}"#
      ),
      pods: payload(
        "Pods",
        #"{"items":[{"metadata":{"name":"a","namespace":"apps","labels":{"app":"api"},"ownerReferences":[{"kind":"ReplicaSet","name":"api-abc"}]},"spec":{"containers":[{"name":"api","resources":{"requests":{"cpu":"200m","memory":"256Mi"},"limits":{"cpu":"1000m","memory":"1Gi"}}}]},"status":{"phase":"Running","containerStatuses":[{"name":"api","ready":true,"restartCount":2,"lastState":{"terminated":{"reason":"OOMKilled","exitCode":137}}}]}},{"metadata":{"name":"b","namespace":"apps"},"status":{"phase":"Pending"}}]}"#
      ),
      namespaces: payload(
        "Namespaces",
        #"{"items":[{"metadata":{"name":"default"}},{"metadata":{"name":"apps"}}]}"#
      ),
      workloads: payload(
        "Workloads",
        #"{"items":[{"kind":"Deployment","metadata":{"name":"api","namespace":"apps"},"status":{"replicas":3,"readyReplicas":2}}]}"#
      ),
      network: payload(
        "Network",
        #"{"items":[{"kind":"Ingress","metadata":{"name":"api","namespace":"apps"},"spec":{"rules":[{"host":"api.example.com"}]},"status":{"loadBalancer":{"ingress":[{"hostname":"internal-alb.example.com"}]}}},{"kind":"Service","metadata":{"name":"api-service","namespace":"apps"},"spec":{"selector":{"app":"api"},"type":"ClusterIP","clusterIP":"10.0.0.10","ports":[{"port":80,"protocol":"TCP"}]}}]}"#
      ),
      configMaps: payload(
        "ConfigMaps",
        "apps                 api-config                 2026-01-02T03:04:05Z\n"
      ),
      secrets: payload(
        "Secrets metadata",
        "apps                 api-token                  Opaque                 2026-01-02T03:04:05Z\n"
      ),
      warnings: payload(
        "Warnings",
        #"{"items":[{"metadata":{"name":"warning","namespace":"apps"},"type":"Warning"}]}"#
      ),
      topPods: payload("Pod resource metrics", "apps a 800m 900Mi\n"),
      topNodes: payload("Node resource metrics", "node-a 800m 80% 4Gi 76%\n")
    )

    expect(
      data.snapshot.readyNodes == 1 && data.snapshot.totalNodes == 2, "node readiness is counted")
    expect(data.snapshot.runningPods == 1 && data.snapshot.totalPods == 2, "pod phases are counted")
    expect(data.workloads.first?.status == "Degraded", "workload readiness becomes health status")
    expect(
      data.networkResources.first?.endpoint == "internal-alb.example.com",
      "Ingress load balancer hostname is retained"
    )
    expect(data.nodes.count == 2 && data.pods.count == 2, "Nodes and Pods populate resource tabs")
    expect(data.namespaces.count == 2, "Namespaces populate their resource tab")
    expect(data.configMaps.first?.name == "api-config", "ConfigMap metadata is parsed")
    expect(
      data.secrets.first?.name == "api-token" && data.secrets.first?.type == "Opaque",
      "Secret metadata is parsed without secret values"
    )
    expect(
      data.metrics.pods.first?.cpuPercentOfLimit == 80, "Pod CPU usage is compared with its limit")
    expect(
      data.metrics.alerts.contains { $0.id.hasPrefix("oom/") },
      "OOMKilled containers become resource alerts")
    expect(
      data.metrics.alerts.contains { $0.id.hasPrefix("node-memory/") },
      "Node usage above 75% becomes an alert")
    expect(data.pods.first?.services == ["api-service"], "Service selectors map to consuming Pods")
    expect(
      data.networkResources.first(where: { $0.kind == "Service" })?.portNumbers == [80],
      "Service ports are retained for exact port-forward commands"
    )
    expect(data.pods.first?.ownerName == "api-abc", "Pod owner context is retained")
  }

  private static func checkAWSInventoryDecoding() {
    let loadBalancerData = Data(
      #"{"LoadBalancers":[{"LoadBalancerArn":"arn:aws:elasticloadbalancing:us-east-1:123:loadbalancer/app/api/abc","LoadBalancerName":"api","DNSName":"api-123.us-east-1.elb.amazonaws.com","Scheme":"internet-facing","Type":"application","State":{"Code":"active"},"VpcId":"vpc-123","AvailabilityZones":[{"ZoneName":"us-east-1a"},{"ZoneName":"us-east-1b"}]}]}"#
        .utf8
    )
    let certificateData = Data(
      #"{"CertificateSummaryList":[{"CertificateArn":"arn:aws:acm:us-east-1:123:certificate/abc","DomainName":"api.example.com","Status":"ISSUED","InUse":true,"NotAfter":"2027-01-02T03:04:05+00:00"}]}"#
        .utf8
    )
    let targetGroupData = Data(
      #"{"TargetGroups":[{"TargetGroupArn":"arn:aws:elasticloadbalancing:us-east-1:123:targetgroup/api/abc","TargetGroupName":"api","Protocol":"HTTP","Port":8080,"TargetType":"ip","VpcId":"vpc-123","HealthCheckProtocol":"HTTP","HealthCheckPath":"/health","LoadBalancerArns":[]}]}"#
        .utf8
    )
    let networkingData = Data(
      #"{"Vpcs":[{"VpcId":"vpc-123","CidrBlock":"10.0.0.0/16","State":"available","IsDefault":false,"Tags":[{"Key":"Name","Value":"production"}]}]}"#
        .utf8
    )
    let subnetData = Data(
      #"{"Subnets":[{"SubnetId":"subnet-123","VpcId":"vpc-123","CidrBlock":"10.0.1.0/24","AvailabilityZone":"us-east-1a","AvailableIpAddressCount":240,"MapPublicIpOnLaunch":false,"Tags":[]}]}"#
        .utf8
    )
    let securityGroupData = Data(
      #"{"SecurityGroups":[{"GroupId":"sg-123","GroupName":"api","Description":"API access","VpcId":"vpc-123","IpPermissions":[{}],"IpPermissionsEgress":[{}],"Tags":[]}]}"#
        .utf8
    )
    do {
      let loadBalancers = try JSONDecoder().decode(
        AWSLoadBalancersResponse.self, from: loadBalancerData)
      let certificates = try JSONDecoder().decode(
        AWSCertificatesResponse.self, from: certificateData)
      let targetGroups = try JSONDecoder().decode(
        AWSTargetGroupsResponse.self, from: targetGroupData)
      let vpcs = try JSONDecoder().decode(AWSVPCsResponse.self, from: networkingData)
      let subnets = try JSONDecoder().decode(AWSSubnetsResponse.self, from: subnetData)
      let securityGroups = try JSONDecoder().decode(
        AWSSecurityGroupsResponse.self, from: securityGroupData)
      expect(loadBalancers.loadBalancers.first?.state?.code == "active", "ELBv2 state is decoded")
      expect(certificates.certificateSummaryList.first?.inUse == true, "ACM usage is decoded")
      expect(
        targetGroups.targetGroups.first?.healthCheckPath == "/health",
        "Target group routing context is decoded"
      )
      expect(vpcs.vpcs.first?.cidrBlock == "10.0.0.0/16", "VPC networking context is decoded")
      expect(subnets.subnets.first?.availableIPs == 240, "Subnet capacity context is decoded")
      expect(
        securityGroups.securityGroups.first?.inboundRules?.count == 1,
        "Security-group rule counts are decoded"
      )
    } catch {
      failures += 1
      fputs("✗ AWS decoding failed: \(error)\n", stderr)
    }
  }

  private static func checkFinderPathToolDiscovery() {
    let fileManager = FileManager.default
    let temporaryDirectory = fileManager.temporaryDirectory
      .appendingPathComponent("cluster-tool-locator-\(UUID().uuidString)", isDirectory: true)
    do {
      try fileManager.createDirectory(at: temporaryDirectory, withIntermediateDirectories: false)
      defer { try? fileManager.removeItem(at: temporaryDirectory) }
      let toolURL = temporaryDirectory.appendingPathComponent("sample-tool")
      try Data("#!/bin/sh\nexit 0\n".utf8).write(to: toolURL)
      try fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: toolURL.path)

      let locator = ToolLocator(
        environment: ["PATH": "/usr/bin:/bin"],
        bundleResourcesURL: nil,
        homeDirectory: temporaryDirectory,
        additionalSearchDirectories: [temporaryDirectory]
      )
      expect(
        locator.locate("sample-tool") == toolURL.path,
        "Finder-limited PATH still discovers tools in managed locations"
      )
      expect(
        locator.executableSearchPath().contains("/usr/local/bin"),
        "desktop tool PATH includes standard Homebrew and local locations"
      )
    } catch {
      failures += 1
      fputs("✗ tool locator check failed: \(error)\n", stderr)
    }
  }

  private static func checkEmbeddedTerminalCommandParsing() {
    do {
      let launcher = TerminalCommandParser()
      let read = try launcher.parse("kubectl get pods -n 'team-a'")
      let write = try launcher.parse("delete pod broken -n team-a")
      let prefixedWrite = try launcher.parse("kubectl -n default delete pod demo")
      let rollout = try launcher.parse("kubectl rollout restart deployment/api")
      let shell = try launcher.parse("aws sts get-caller-identity | jq .Account")
      let shellCopy = try launcher.parse("cp file1 file2")
      let shellWait = try launcher.parse("wait 2")
      let shellSet = try launcher.parse("set -x")
      let sudo = try launcher.parse("sudo whoami")
      let pipedKubectl = try launcher.parse("kubectl get pods | grep api")
      expect(
        read.arguments == ["get", "pods", "-n", "team-a"],
        "embedded terminal kubectl arguments are tokenized without a shell")
      expect(!read.requiresConfirmation, "read-only kubectl commands run without mutation warning")
      expect(write.requiresConfirmation, "mutating kubectl commands require confirmation")
      expect(
        prefixedWrite.requiresConfirmation,
        "global kubectl flags cannot bypass mutation confirmation")
      expect(rollout.requiresConfirmation, "rollout commands require mutation confirmation")
      expect(
        shell.shellCommand == "aws sts get-caller-identity | jq .Account",
        "arbitrary shell commands are preserved for the embedded terminal")
      expect(shellCopy.shellCommand == "cp file1 file2", "shell cp is not misclassified as kubectl")
      expect(shellWait.shellCommand == "wait 2", "shell wait is not misclassified as kubectl")
      expect(shellSet.shellCommand == "set -x", "shell set is not misclassified as kubectl")
      expect(sudo.requiresConfirmation, "sudo commands require administrator confirmation")
      expect(
        pipedKubectl.shellCommand == "kubectl get pods | grep api",
        "kubectl pipelines run through the embedded shell")
    } catch {
      failures += 1
      fputs("✗ embedded terminal parser check failed: \(error)\n", stderr)
    }
  }

  @MainActor
  private static func checkEmbeddedTerminalExecution() async {
    let session = EmbeddedTerminalSession()
    do {
      let command = try TerminalCommandParser().parse("printf 'embedded-output'")
      try session.run(context: "test-context", command: command)
      for _ in 0..<50 where session.isRunning {
        try? await Task.sleep(for: .milliseconds(50))
      }
      expect(
        session.output.contains("embedded-output"),
        "embedded terminal streams command output inside Cluster")
      expect(!session.isRunning, "embedded terminal reports command completion")

      let contextResult = try await ProcessRunner().run(
        tool: "kubectl", arguments: ["config", "current-context"], timeout: 5)
      let context = contextResult.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
      let pipelineSession = EmbeddedTerminalSession()
      let pipeline = try TerminalCommandParser().parse(
        "kubectl version --client -o json | head -c 1")
      try pipelineSession.run(context: context, command: pipeline)
      for _ in 0..<80 where pipelineSession.isRunning {
        try? await Task.sleep(for: .milliseconds(50))
      }
      expect(
        pipelineSession.output.contains("{"),
        "embedded kubectl pipelines preserve argument quoting")
    } catch {
      failures += 1
      fputs("✗ embedded terminal execution check failed: \(error)\n", stderr)
    }
  }

  @MainActor
  private static func checkTerminalTabs() async {
    let workspace = TerminalWorkspace()
    let firstID = workspace.selectedID
    workspace.addTab()
    expect(workspace.tabs.count == 2, "embedded terminal supports multiple tabs")
    expect(workspace.selectedID != firstID, "new terminal tab becomes active")
    workspace.close(workspace.selectedID)
    expect(
      workspace.tabs.count == 1 && workspace.selectedID == firstID,
      "closing a terminal tab preserves another session")
  }

  private static func checkProcessArguments() async {
    let literal = "$(uname); echo injected"
    do {
      let result = try await ProcessRunner().run(
        tool: "printf",
        arguments: ["%s", literal],
        timeout: 5
      )
      expect(result.stdoutString == literal, "external command arguments bypass shell evaluation")
    } catch {
      failures += 1
      fputs("✗ process runner check failed: \(error)\n", stderr)
    }
  }

  private static func payload(_ label: String, _ json: String) -> CommandPayload {
    CommandPayload(label: label, data: Data(json.utf8), error: nil)
  }
}
