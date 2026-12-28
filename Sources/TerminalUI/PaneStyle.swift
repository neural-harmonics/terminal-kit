import TerminalRuntime
import SwiftUI
import SwiftTerm

public struct ShellPalette: Codable, Hashable, Identifiable {
    public init(id: String, background: Int, foreground: Int, cursor: Int, ansi: [Int]) {
        self.id = id
        self.background = background
        self.foreground = foreground
        self.cursor = cursor
        self.ansi = ansi
    }

    public var id: String
    public var background: Int
    public var foreground: Int
    public var cursor: Int
    public var ansi: [Int]

    public static let midnight = Self(id:"Midnight",background:0x12141A,foreground:0xE6E6E6,cursor:0xCCDDFF,
        ansi:[0x383C49,0xF58080,0x84CE97,0xE9D27E,0x89B4FA,0xCBA6F7,0x89DCEB,0xCED4DA,
              0x676E80,0xFFA3A3,0xA9E3AE,0xF7E7B0,0xA8CBFA,0xDABCF8,0x9DF3ED,0xFFFFFF])
    public static let evergreen = Self(id:"Evergreen",background:0x092B28,foreground:0xC6F3D7,cursor:0x70EDBD,ansi:midnight.ansi)
    public static let paper = Self(id:"Paper",background:0xFAF5E9,foreground:0x322F29,cursor:0x8D4813,
        ansi:[0x25231F,0xAA3322,0x1F6647,0x805209,0x184D83,0x724E94,0x246064,0x6E6C65,
              0x524E45,0xC0392B,0x25785A,0xA16E22,0x3468A3,0x865BA8,0x2E7C89,0x827F77])

    public static func parse(_ data:Data, name:String) throws -> Self {
        guard !name.isEmpty, data.count <= 1_048_576,
              let plist = try PropertyListSerialization.propertyList(from:data,format:nil) as? [String:Any] else {
            throw RemoteFailure("Invalid iTerm color scheme.")
        }
        func rgb(_ key:String) throws -> Int {
            guard let color = plist[key+" Color"] as? [String:Any] else { throw RemoteFailure("Missing "+key+" color.") }
            var result = 0
            for component in ["Red","Green","Blue"] {
                guard let value = color[component+" Component"] as? Double, value.isFinite, (0...1).contains(value) else {
                    throw RemoteFailure("Invalid "+key+" color.")
                }
                result = result << 8 | Int((value*255).rounded())
            }
            return result
        }
        let foreground = try rgb("Foreground")
        return try Self(id:name,background:rgb("Background"),foreground:foreground,cursor:(try? rgb("Cursor")) ?? foreground,
                        ansi:(0..<16).map { try rgb("Ansi \($0)") })
    }

    public static func color(_ value:Int) -> NSColor {
        NSColor(srgbRed:CGFloat(value >> 16 & 255)/255,green:CGFloat(value >> 8 & 255)/255,
                blue:CGFloat(value & 255)/255,alpha:1)
    }

    @MainActor public func apply(to view:TerminalView) {
        view.nativeBackgroundColor = Self.color(background)
        view.nativeForegroundColor = Self.color(foreground)
        view.caretColor = Self.color(cursor)
        guard ansi.count == 16 else { return }
        view.installColors(ansi.map {
            SwiftTerm.Color(red:UInt16(($0 >> 16) & 255)*257,green:UInt16(($0 >> 8) & 255)*257,blue:UInt16($0 & 255)*257)
        })
        view.needsDisplay = true
    }
}

public struct TerminalProfile: Identifiable, Codable, Hashable {
    public init(id: UUID = UUID(), name: String = "New profile", family: String = "", points: Int = 14, theme: String = ShellPalette.midnight.id, shape: Shape = .block, blink: Bool = true, scrollback: Int = 10_000, blocks: Bool? = nil) {
        self.id = id
        self.name = name
        self.family = family
        self.points = points
        self.theme = theme
        self.shape = shape
        self.blink = blink
        self.scrollback = scrollback
        self.blocks = blocks
    }

    public enum Shape: String, Codable, CaseIterable { case block, bar, underline }
    public var id = UUID()
    public var name = "New profile"
    public var family = ""
    public var points = 14
    public var theme = ShellPalette.midnight.id
    public var shape = Shape.block
    public var blink = true
    public var scrollback = 10_000
    public var blocks:Bool?

    public var cursor:CursorStyle {
        switch shape {
        case .block: blink ? .blinkBlock : .steadyBlock
        case .bar: blink ? .blinkBar : .steadyBar
        case .underline: blink ? .blinkUnderline : .steadyUnderline
        }
    }
    public var font:NSFont {
        let size = CGFloat(points)
        if !family.isEmpty, let font = NSFontManager.shared.font(withFamily:family,traits:[],weight:5,size:size) { return font }
        return .monospacedSystemFont(ofSize:size,weight:.regular)
    }
}

public struct PaneStyle:Hashable {
    public init(profile: TerminalProfile, palette: ShellPalette) {
        self.profile = profile
        self.palette = palette
    }

    public var profile:TerminalProfile
    public var palette:ShellPalette
    @MainActor public func apply(to view:TerminalView, previous:PaneStyle? = nil) {
        if view.font != profile.font { view.font = profile.font }
        if previous?.palette != palette { palette.apply(to:view) }
        if previous?.profile.scrollback != profile.scrollback { view.changeScrollback(min(100_000,max(100,profile.scrollback))) }
        // Zoom and palette changes must not replace a program's cursor shape.
        if previous?.profile.id != profile.id || previous?.profile.cursor != profile.cursor {
            view.getTerminal().setCursorStyle(profile.cursor)
        }
    }
}
