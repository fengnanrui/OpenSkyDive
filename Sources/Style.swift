import SwiftUI

extension Color {
    static let sea = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        ? NSColor(srgbRed: 0.31, green: 0.84, blue: 0.74, alpha: 1)
        : NSColor(srgbRed: 0.02, green: 0.42, blue: 0.39, alpha: 1)
    })
    static let deep = Color(red: 0.025, green: 0.39, blue: 0.36)
    static let canvas = Color(nsColor: .textBackgroundColor)
    static let wash = Color.sea.opacity(0.065)
}

struct Emblem: View {
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 11).fill(LinearGradient(colors: [.teal, .deep], startPoint: .topLeading, endPoint: .bottomTrailing))
            Image(systemName: "paperplane.fill").font(.system(size: 19, weight: .medium)).foregroundStyle(.white)
        }.frame(width: 36, height: 36)
    }
}

struct Solid: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
            .padding(.horizontal, 15).frame(height: 34)
            .background(Color.deep.opacity(enabled ? (configuration.isPressed ? 0.72 : 1) : 0.40), in: RoundedRectangle(cornerRadius: 10))
            .contentShape(Rectangle())
    }
}

struct Caption: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text.uppercased()).font(.system(size: 10.5, weight: .bold)).tracking(1.25).foregroundStyle(.secondary)
    }
}

extension View {
    func panel(_ background: Color = .canvas, radius: CGFloat = 14) -> some View {
        self.background(background, in: RoundedRectangle(cornerRadius: radius))
            .overlay(RoundedRectangle(cornerRadius: radius).strokeBorder(Color.primary.opacity(0.10)))
    }
}
