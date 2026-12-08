import SwiftUI
import QuiverKit

extension Color {
    init(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        let v = UInt64(s, radix: 16) ?? 0x888888
        self.init(.sRGB, red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255, blue: Double(v & 0xFF) / 255)
    }
}

/// The coloured letter badge used for a profile everywhere.
struct ProfileBadge: View {
    let profile: Profile
    var size: CGFloat = 24

    var body: some View {
        Text(profile.initial)
            .font(.system(size: size * 0.5, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(Circle().fill(Color(hex: profile.colorHex)))
            .accessibilityHidden(true)
    }
}

struct ColorDot: View {
    let hex: String
    var size: CGFloat = 8
    var body: some View { Circle().fill(Color(hex: hex)).frame(width: size, height: size).accessibilityHidden(true) }
}

/// A small rounded label, like "Active" or "Safe".
struct Tag: View {
    enum Style { case neutral, good, warn, accent }
    let text: String
    var style: Style = .neutral

    var body: some View {
        Text(text)
            .font(.caption2.weight(.medium))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .foregroundStyle(fg)
            .background(RoundedRectangle(cornerRadius: 4).fill(bg))
    }

    private var fg: Color {
        switch style {
        case .neutral: .secondary
        case .good: .green
        case .warn: .orange
        case .accent: .accentColor
        }
    }

    private var bg: Color {
        switch style {
        case .neutral: Color.secondary.opacity(0.12)
        case .good: Color.green.opacity(0.14)
        case .warn: Color.orange.opacity(0.16)
        case .accent: Color.accentColor.opacity(0.14)
        }
    }
}

/// Weekly % colour: calm until it gets close to the limit.
func usageColor(_ pct: Double?) -> Color {
    guard let pct else { return .secondary }
    if pct >= 90 { return .red }
    if pct >= 70 { return .orange }
    return .green
}

func relative(_ date: Date?) -> String {
    guard let date else { return "never" }
    let f = RelativeDateTimeFormatter()
    f.unitsStyle = .full
    return f.localizedString(for: date, relativeTo: Date())
}

func shortDate(_ date: Date) -> String {
    let cal = Calendar.current
    if cal.isDateInToday(date) { return date.formatted(date: .omitted, time: .shortened) }
    if cal.isDate(date, equalTo: Date(), toGranularity: .year) { return date.formatted(.dateTime.month(.abbreviated).day()) }
    return date.formatted(.dateTime.year().month(.abbreviated).day())
}

func abbreviatedPath(_ path: String) -> String {
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    return path.hasPrefix(home) ? "~" + path.dropFirst(home.count) : path
}

/// A horizontal meter for a percentage.
struct Meter: View {
    let value: Double?
    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.secondary.opacity(0.18))
                Capsule().fill(usageColor(value)).frame(width: geo.size.width * min(1, max(0, (value ?? 0) / 100)))
            }
        }
        .frame(height: 6)
        .accessibilityElement()
        .accessibilityLabel(value.map { "\(Int($0.rounded())) percent" } ?? "No reading")
    }
}
