import AppKit
import SwiftUI

enum SearchAppearance: String, CaseIterable, Identifiable {
    case dark, light

    var id: Self { self }
    var title: String { self == .dark ? "深色" : "浅色" }
    var colorScheme: ColorScheme { self == .dark ? .dark : .light }
    var windowAppearance: NSAppearance? { NSAppearance(named: self == .dark ? .darkAqua : .aqua) }
}

enum SearchTheme: String, CaseIterable, Identifiable {
    case glacier = "冰川蓝"
    case jade = "翡翠青"
    case iris = "鸢尾紫"

    var id: Self { self }
}

struct SearchPalette {
    let appearance: SearchAppearance
    let theme: SearchTheme
    let surface: Color
    let wash: Color
    let rim: Color
    let light: Color
    let ink: Color
    let secondary: Color
    let accent: Color
    let actionTop: Color

    var usesOriginalGlass: Bool { appearance == .dark && theme == .glacier }
    var actionInk: Color { appearance == .dark ? surface : .white }
    var field: Color { appearance == .dark ? .black.opacity(0.24) : accent.opacity(0.10) }
    var card: Color { appearance == .dark ? ink.opacity(0.055) : .white.opacity(0.40) }
    var selected: Color { accent.opacity(appearance == .dark ? 0.17 : 0.095) }
    var border: Color { ink.opacity(appearance == .dark ? 0.17 : 0.12) }
    var control: Color { ink.opacity(0.075) }
    var hover: Color { ink.opacity(0.13) }
    var pearl: Color { appearance == .light ? Self.color(0xEEBBD8) : rim }

    init(appearance: SearchAppearance, theme: SearchTheme) {
        self.appearance = appearance
        self.theme = theme
        let colors: (surface: UInt32, wash: UInt32, rim: UInt32, light: UInt32,
                     ink: UInt32, secondary: UInt32, accent: UInt32, actionTop: UInt32)
        switch (appearance, theme) {
        case (.dark, .glacier):
            colors = (0x0C192B, 0x173A59, 0x68C8F8, 0xC7F0FF, 0xF0F8FF, 0xB4C8DA, 0x94D9FF, 0xE3F6FF)
        case (.light, .glacier):
            colors = (0xF0F7FF, 0xBFDDF6, 0x6DAFE2, 0xFAFDFF, 0x0D2643, 0x405C78, 0x07519B, 0x1266AD)
        case (.dark, .jade):
            colors = (0x0A221C, 0x164738, 0x61C49C, 0xBBF8D5, 0xEDF9F3, 0xB4CBC0, 0xA0E9BE, 0xDAFBE8)
        case (.light, .jade):
            colors = (0xF1F9F2, 0xD1EAD7, 0x80BEA3, 0xFCFFF3, 0x102E25, 0x435F52, 0x146043, 0x167352)
        case (.dark, .iris):
            colors = (0x21162C, 0x492E60, 0xAA79D4, 0xE6BDF3, 0xFAF2FD, 0xCFBFD9, 0xDFC1FA, 0xF8E9FF)
        case (.light, .iris):
            colors = (0xFAF3FB, 0xE2D4FA, 0xAE91D3, 0xFFF3F9, 0x2C1746, 0x5E4A71, 0x6131A8, 0x713FBA)
        }
        surface = Self.color(colors.surface)
        wash = Self.color(colors.wash)
        rim = Self.color(colors.rim)
        light = Self.color(colors.light)
        ink = Self.color(colors.ink)
        secondary = Self.color(colors.secondary)
        accent = Self.color(colors.accent)
        actionTop = Self.color(colors.actionTop)
    }

    private static func color(_ value: UInt32) -> Color {
        Color(red: Double((value >> 16) & 0xFF) / 255,
              green: Double((value >> 8) & 0xFF) / 255,
              blue: Double(value & 0xFF) / 255)
    }
}

private struct SearchPaletteKey: EnvironmentKey {
    static let defaultValue = SearchPalette(appearance: .dark, theme: .glacier)
}

extension EnvironmentValues {
    var searchPalette: SearchPalette {
        get { self[SearchPaletteKey.self] }
        set { self[SearchPaletteKey.self] = newValue }
    }
}

extension View {
    func searchAppearance(_ palette: SearchPalette) -> some View {
        environment(\.searchPalette, palette)
            .environment(\.colorScheme, palette.appearance.colorScheme)
            .tint(palette.accent)
    }
}

private struct BackdropMaterial: NSViewRepresentable {
    let material: NSVisualEffectView.Material

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.blendingMode = .behindWindow
        view.material = material
        view.state = .active
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

struct ThemeSurface<Outline: InsettableShape>: View {
    let outline: Outline
    let palette: SearchPalette
    let opacity: Double
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private var glacierTint: Color { Color(red: 0.62, green: 0.84, blue: 1) }

    var body: some View {
        GeometryReader { proxy in
            let length = max(1, min(proxy.size.width, proxy.size.height))
            ZStack {
                if palette.usesOriginalGlass {
                    originalGlass
                } else {
                    if !reduceTransparency { BackdropMaterial(material: .underWindowBackground) }
                    LinearGradient(stops: [.init(color: palette.wash, location: 0),
                                           .init(color: palette.surface, location: 0.66)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                        .opacity(reduceTransparency ? 1 : 0.80 + 0.20 * opacity)
                    if !reduceTransparency { lighting(length: length) }
                }
            }
            .clipShape(outline)
            .overlay { glassEdge }
            .overlay {
                outline.strokeBorder(
                    RadialGradient(colors: [.white.opacity(0.86), .clear],
                                   center: UnitPoint(x: 0.18, y: 0), startRadius: 1, endRadius: 110),
                    lineWidth: 1.8
                )
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var originalGlass: some View {
        ZStack {
            if reduceTransparency {
                Color(red: 0.1, green: 0.14, blue: 0.2)
            } else {
                BackdropMaterial(material: .hudWindow).opacity(0.28 + opacity * 0.55)
            }
            LinearGradient(colors: [glacierTint.opacity(0.15),
                                    Color(red: 0.055, green: 0.08, blue: 0.15).opacity(0.30 + opacity * 0.53),
                                    Color(red: 0.14, green: 0.16, blue: 0.26).opacity(0.22 + opacity * 0.54)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
        }
    }

    private var glassEdge: some View {
        let stops = palette.usesOriginalGlass
            ? [Color.white.opacity(0.9), glacierTint.opacity(0.43), .white.opacity(0.12),
               Color(red: 0.82, green: 0.78, blue: 1).opacity(0.78)]
            : [palette.light.opacity(0.93), palette.rim.opacity(0.54),
               palette.light.opacity(0.20), palette.rim.opacity(0.78)]
        return outline.strokeBorder(
            LinearGradient(colors: stops, startPoint: .topLeading, endPoint: .bottomTrailing),
            lineWidth: 1.3
        )
    }

    @ViewBuilder private func lighting(length: CGFloat) -> some View {
        switch palette.theme {
        case .glacier:
            Canvas { context, size in
                let depth = min(11, size.height * 0.18)
                let span = size.width
                let facets: [[CGPoint]] = [
                    [.zero, CGPoint(x: span * 0.33, y: 0), CGPoint(x: span * 0.12, y: depth * 0.38),
                     CGPoint(x: 0, y: depth)],
                    [CGPoint(x: span * 0.18, y: 0), CGPoint(x: span * 0.53, y: 0),
                     CGPoint(x: span * 0.34, y: depth * 0.42)],
                    [CGPoint(x: span * 0.43, y: 0), CGPoint(x: span * 0.78, y: 0),
                     CGPoint(x: span * 0.57, y: depth * 0.32)],
                    [CGPoint(x: 0, y: 0), CGPoint(x: min(7, depth * 0.67), y: size.height * 0.2),
                     CGPoint(x: 0, y: size.height * 0.5)]
                ]
                for facet in facets {
                    var path = Path()
                    path.addLines(facet)
                    path.closeSubpath()
                    context.fill(path, with: .linearGradient(
                        .init(colors: [palette.light.opacity(0.52), palette.rim.opacity(0.06)]),
                        startPoint: .zero, endPoint: CGPoint(x: span * 0.76, y: depth)
                    ))
                }
            }
        case .jade:
            RadialGradient(colors: [palette.light.opacity(0.41), palette.rim.opacity(0.16), .clear],
                           center: .topLeading, startRadius: 1, endRadius: length * 0.56)
            RadialGradient(colors: [palette.rim.opacity(0.29), .clear],
                           center: .bottomTrailing, startRadius: 1, endRadius: length * 0.48)
        case .iris:
            RadialGradient(colors: [palette.light.opacity(0.33), palette.rim.opacity(0.13), .clear],
                           center: UnitPoint(x: 0.69, y: 0), startRadius: 1, endRadius: length * 0.73)
            RadialGradient(colors: [palette.pearl.opacity(0.30), .clear],
                           center: .bottomTrailing, startRadius: 1, endRadius: length * 0.62)
        }
    }
}

struct ThemedOrb: View {
    let palette: SearchPalette
    let opacity: Double
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        GeometryReader { proxy in
            let size = min(proxy.size.width, proxy.size.height)
            ZStack {
                if let artwork = OrbArtwork.image {
                    Image(nsImage: artwork)
                        .renderingMode(.original)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                }
                if !palette.usesOriginalGlass {
                    Circle().strokeBorder(
                        LinearGradient(colors: [palette.light.opacity(0.76), palette.rim.opacity(0.22),
                                                palette.rim.opacity(0.69)],
                                       startPoint: .topLeading, endPoint: .bottomTrailing),
                        lineWidth: 1.2
                    ).padding(size * 0.055)
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .opacity(reduceTransparency ? 1 : 0.65 + 0.35 * opacity)
        .accessibilityHidden(true)
    }
}
