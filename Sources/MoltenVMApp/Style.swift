import SwiftUI

enum Theme {
    static let background = Color.black
    static let card = Color(white: 0.085)
    static let field = Color(white: 0.13)
    static let line = Color(white: 0.18)
    static let secondary = Color(white: 0.66)
    static let accent = Color(red: 1.0, green: 0.42, blue: 0.16)
}

struct Card<Content: View>: View {
    var title: String?
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let title { Text(title).font(.headline) }
            content
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 14))
    }
}

struct PrimaryButton: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(enabled ? .black : Theme.secondary)
            .padding(.horizontal, 22).frame(height: 40)
            .background(enabled ? Theme.accent : Theme.field, in: Capsule())
            .opacity(configuration.isPressed ? 0.75 : 1)
            .contentShape(Capsule())
    }
}

struct QuietButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 14, weight: .medium))
            .padding(.horizontal, 16).frame(height: 40)
            .background(Color(white: configuration.isPressed ? 0.24 : 0.16), in: Capsule())
            .contentShape(Capsule())
    }
}

/// A setting with a plain-language explanation and a switch.
struct SwitchRow: View {
    let title: String, detail: String, icon: String
    @Binding var isOn: Bool
    var body: some View {
        Toggle(isOn: $isOn) {
            HStack(spacing: 12) {
                Image(systemName: icon).font(.system(size: 15)).frame(width: 22).foregroundStyle(Theme.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                    Text(detail).font(.callout).foregroundStyle(Theme.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 12)
            }
        }
        .toggleStyle(.switch)
        .tint(Theme.accent)
    }
}

struct PerformancePicker: View {
    let selected: Performance?
    let pick: (Performance) -> Void
    var body: some View {
        HStack(spacing: 10) {
            ForEach(Performance.allCases) { p in
                Button { pick(p) } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(p.rawValue).font(.system(size: 14, weight: .semibold))
                        Text(p.blurb).font(.caption).foregroundStyle(Theme.secondary).lineLimit(2, reservesSpace: true)
                        Text("\(p.memoryGB) GB memory").font(.caption).foregroundStyle(Theme.secondary)
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.field, in: RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(selected == p ? Theme.accent : .clear, lineWidth: 2))
                    .contentShape(RoundedRectangle(cornerRadius: 10))
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected == p ? .isSelected : [])
            }
        }
    }
}
