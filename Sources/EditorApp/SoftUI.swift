import SwiftUI

/// The app's controls for windows made with SwiftUI: the same looks as in `Controls`.
extension Color {
    init(_ theme: NSColor) { self.init(nsColor: theme) }
}

struct SoftStyle: ButtonStyle {
    var look = SoftButton.Look.plain
    @Environment(\.isEnabled) private var enabled
    @State private var hovered = false

    func makeBody(configuration c: Configuration) -> some View {
        let back: Color = switch look {
        case .main: Color(Theme.you).opacity(c.isPressed ? 0.75 : 1)
        case .plain: Color(c.isPressed ? Theme.raised : hovered ? Theme.controlHover : Theme.control)
        case .bare: hovered ? Color(Theme.control) : .clear
        }
        c.label
            .font(.system(size: 12, weight: look == .main ? .semibold : .medium))
            .foregroundStyle(Color(look == .main ? Theme.onYou : look == .bare && !hovered ? Theme.quiet : Theme.text))
            .padding(.horizontal, look == .main ? 14 : look == .bare ? 7 : 11)
            .frame(height: look == .main ? 28 : 26)
            .background(back, in: .rect(cornerRadius: Theme.controlRadius, style: .continuous))
            .opacity(enabled ? 1 : 0.4)
            .contentShape(.rect)
            .onHover { hovered = $0 }
    }
}

/// A field to type in: dark, round, amber while it is typed in.
struct SoftInput: ViewModifier {
    @FocusState private var typing: Bool

    func body(content: Content) -> some View {
        content
            .textFieldStyle(.plain)
            .font(.system(size: 12))
            .foregroundStyle(Color(Theme.text))
            .focused($typing)
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(Color(typing ? Theme.ground : Theme.control), in: .rect(cornerRadius: Theme.controlRadius - 1, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: Theme.controlRadius - 1, style: .continuous).strokeBorder(Color(Theme.you), lineWidth: typing ? 1.5 : 0) }
    }
}

extension View {
    func soft(_ look: SoftButton.Look = .plain) -> some View { buttonStyle(SoftStyle(look: look)) }
    func softInput() -> some View { modifier(SoftInput()) }
    func quiet(_ size: CGFloat = 12) -> some View { font(.system(size: size)).foregroundStyle(Color(Theme.quiet)) }
}

/// A window beside the main one that shows a SwiftUI view.
@MainActor
func sideWindow(_ title: String, _ size: NSSize, least: NSSize, _ view: some View) -> NSWindowController {
    let w = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
    w.title = title
    Theme.dress(w)
    w.isReleasedWhenClosed = false
    let host = NSHostingView(rootView: view.tint(Color(Theme.you)))
    host.sizingOptions = []
    w.contentView = host
    w.contentMinSize = least
    w.center()
    return NSWindowController(window: w)
}
