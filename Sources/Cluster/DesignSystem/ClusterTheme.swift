import SwiftUI

enum ClusterTheme {
  static let canvas = Color(red: 0.047, green: 0.059, blue: 0.075)
  static let sidebar = Color(red: 0.035, green: 0.043, blue: 0.055)
  static let surface = Color(red: 0.071, green: 0.090, blue: 0.114)
  static let surfaceRaised = Color(red: 0.090, green: 0.114, blue: 0.141)
  static let border = Color(red: 0.157, green: 0.192, blue: 0.231)
  static let primaryText = Color(red: 0.902, green: 0.929, blue: 0.953)
  static let secondaryText = Color(red: 0.616, green: 0.655, blue: 0.702)
  static let mutedText = Color(red: 0.400, green: 0.443, blue: 0.490)
  static let accent = Color(red: 0.545, green: 0.655, blue: 0.780)
  static let accentSoft = Color(red: 0.110, green: 0.149, blue: 0.196)
  static let success = Color(red: 0.337, green: 0.827, blue: 0.392)
  static let warning = Color(red: 0.824, green: 0.600, blue: 0.133)
  static let danger = Color(red: 0.973, green: 0.318, blue: 0.286)

  static let cornerRadius: CGFloat = 10
  static let contentPadding: CGFloat = 22
}

struct ClusterPanelModifier: ViewModifier {
  var padding: CGFloat = 16

  func body(content: Content) -> some View {
    content
      .padding(padding)
      .background(ClusterTheme.surface)
      .clipShape(RoundedRectangle(cornerRadius: ClusterTheme.cornerRadius, style: .continuous))
      .overlay {
        RoundedRectangle(cornerRadius: ClusterTheme.cornerRadius, style: .continuous)
          .stroke(ClusterTheme.border, lineWidth: 1)
      }
  }
}

extension View {
  func clusterPanel(padding: CGFloat = 16) -> some View {
    modifier(ClusterPanelModifier(padding: padding))
  }
}

struct SectionTitle: View {
  let title: String
  var subtitle: String?

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(title)
        .font(.system(size: 20, weight: .semibold, design: .rounded))
        .foregroundStyle(ClusterTheme.primaryText)
      if let subtitle {
        Text(subtitle)
          .font(.system(size: 12.5, weight: .regular))
          .foregroundStyle(ClusterTheme.secondaryText)
      }
    }
  }
}

struct MetricCard: View {
  let title: String
  let value: String
  let detail: String
  let systemImage: String
  var tint: Color = ClusterTheme.accent

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      HStack {
        Text(title.uppercased())
          .font(.system(size: 10.5, weight: .semibold))
          .tracking(0.7)
          .foregroundStyle(ClusterTheme.secondaryText)
        Spacer()
        Image(systemName: systemImage)
          .font(.system(size: 14, weight: .medium))
          .foregroundStyle(tint)
      }
      Text(value)
        .font(.system(size: 28, weight: .semibold, design: .rounded))
        .monospacedDigit()
        .foregroundStyle(ClusterTheme.primaryText)
      Text(detail)
        .font(.system(size: 12, weight: .regular))
        .foregroundStyle(ClusterTheme.secondaryText)
        .lineLimit(1)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .clusterPanel()
  }
}

struct StatusPill: View {
  let label: String
  let color: Color

  var body: some View {
    Text(label)
      .font(.system(size: 11, weight: .semibold))
      .foregroundStyle(color)
      .padding(.horizontal, 8)
      .padding(.vertical, 4)
      .background(color.opacity(0.12))
      .clipShape(Capsule())
      .overlay {
        Capsule().stroke(color.opacity(0.28), lineWidth: 1)
      }
  }
}

struct IssueBanner: View {
  let message: String

  var body: some View {
    HStack(alignment: .top, spacing: 10) {
      Image(systemName: "exclamationmark.triangle.fill")
        .foregroundStyle(ClusterTheme.warning)
      Text(message)
        .font(.system(size: 12.5))
        .foregroundStyle(ClusterTheme.primaryText)
        .textSelection(.enabled)
      Spacer(minLength: 0)
    }
    .padding(12)
    .background(ClusterTheme.warning.opacity(0.08))
    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    .overlay {
      RoundedRectangle(cornerRadius: 8, style: .continuous)
        .stroke(ClusterTheme.warning.opacity(0.25), lineWidth: 1)
    }
  }
}

struct ClusterEmptyState: View {
  let title: String
  let message: String
  let systemImage: String

  var body: some View {
    VStack(spacing: 12) {
      Image(systemName: systemImage)
        .font(.system(size: 32, weight: .light))
        .foregroundStyle(ClusterTheme.accent)
      Text(title)
        .font(.system(size: 16, weight: .semibold))
        .foregroundStyle(ClusterTheme.primaryText)
      Text(message)
        .font(.system(size: 12.5))
        .foregroundStyle(ClusterTheme.secondaryText)
        .multilineTextAlignment(.center)
        .frame(maxWidth: 420)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .padding(40)
  }
}
