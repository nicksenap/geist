import AppKit
import GeistCore
import SwiftUI

enum Theme {
    static func dyn(_ light: NSColor, _ dark: NSColor) -> NSColor {
        NSColor(name: nil) { $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light }
    }
    private static func hex(_ v: UInt32, _ a: CGFloat = 1) -> NSColor {
        NSColor(srgbRed: CGFloat((v >> 16) & 0xff) / 255, green: CGFloat((v >> 8) & 0xff) / 255, blue: CGFloat(v & 0xff) / 255, alpha: a)
    }
    static func pair(_ light: UInt32, _ dark: UInt32) -> NSColor { dyn(hex(light), hex(dark)) }
    static let canvasNS = dyn(hex(0xE8E8EA), hex(0x0C0D0F))
    static let paneNS = dyn(hex(0xFFFFFF), hex(0x131417))
    static let raisedNS = dyn(hex(0xF4F4F6), hex(0x1B1D21))
    static let strokeNS = dyn(hex(0x000000, 0.10), hex(0xFFFFFF, 0.09))
    static let textNS = dyn(hex(0x1D1D1F), hex(0xD9DCE1))
    static let secondaryNS = dyn(hex(0x6E6E73), hex(0x868C96))
    static let hoverNS = dyn(hex(0x000000, 0.045), hex(0xFFFFFF, 0.05))
    static let selectedNS = dyn(hex(0x000000, 0.08), hex(0xFFFFFF, 0.09))

    static let canvas = Color(nsColor: canvasNS), pane = Color(nsColor: paneNS), raised = Color(nsColor: raisedNS)
    static let stroke = Color(nsColor: strokeNS), text = Color(nsColor: textNS), secondary = Color(nsColor: secondaryNS)
    static let hover = Color(nsColor: hoverNS), selected = Color(nsColor: selectedNS)

    static let sidebarWidth: CGFloat = 232
    static let radius: CGFloat = 10
    static let titlebar: CGFloat = 40
}

extension Appearance {
    var title: String { rawValue.capitalized }
    var symbol: String {
        switch self {
        case .system: "circle.lefthalf.filled"
        case .light: "sun.max"
        case .dark: "moon"
        }
    }
    var native: NSAppearance? {
        switch self {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }
}

struct SidebarRow<Leading: View>: View {
    let title: String
    var detail: String?
    var selected = false
    var dimmed = false
    @ViewBuilder var leading: () -> Leading
    let action: () -> Void
    @State private var hovering = false
    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                leading().frame(width: 16, height: 16)
                Text(title).lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 4)
                if let detail { Text(detail).foregroundStyle(Theme.secondary).monospacedDigit() }
            }
            .font(.system(size: 13)).foregroundStyle(Theme.text).opacity(dimmed ? 0.38 : 1)
            .padding(.horizontal, 8).frame(height: 28)
            .background(selected ? Theme.selected : (hovering ? Theme.hover : .clear), in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).onHover { hovering = $0 }
    }
}

struct SectionHeader: View {
    let title: String
    var body: some View {
        Text(title).font(.system(size: 11, weight: .medium)).foregroundStyle(Theme.secondary)
            .padding(.horizontal, 8).padding(.top, 14).padding(.bottom, 4).frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct IconButton: View {
    let symbol: String
    let help: String
    var tint: Color = Theme.secondary
    let action: () -> Void
    @State private var hovering = false
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 13, weight: .medium)).foregroundStyle(tint)
                .frame(width: 26, height: 24).background(hovering ? Theme.hover : .clear, in: RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).onHover { hovering = $0 }.help(help)
    }
}

struct PillButtonStyle: ButtonStyle {
    var active = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 12, weight: .medium)).foregroundStyle(active ? Color.black : Theme.text)
            .padding(.horizontal, 10).frame(height: 24)
            .background(
                active ? Color(nsColor: Style.later) : (configuration.isPressed ? Theme.selected : Theme.raised),
                in: RoundedRectangle(cornerRadius: 6)
            )
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.stroke))
    }
}
