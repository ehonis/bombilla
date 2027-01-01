import EditorCore
import Posting
import SwiftUI

/// A menu that leaves the choice on the page, including when the menu is closed.
struct ShareChoice<Value: Hashable>: NSViewRepresentable {
    let label: String
    @Binding var selection: Value
    let items: [Value]
    let words: (Value) -> String

    init(_ label: String, _ selection: Binding<Value>, _ items: [Value], words: @escaping (Value) -> String) {
        self.label = label
        _selection = selection
        self.items = items
        self.words = words
    }

    @MainActor final class Coordinator: NSObject {
        var menu: ShareChoice
        init(_ menu: ShareChoice) { self.menu = menu }
        @objc func changed(_ button: SoftPopUp) {
            let i = button.indexOfSelectedItem
            if menu.items.indices.contains(i) { menu.selection = menu.items[i] }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeNSView(context: Context) -> SoftPopUp {
        let button = SoftPopUp(frame: .zero, pullsDown: false)
        button.target = context.coordinator
        button.action = #selector(Coordinator.changed(_:))
        return button
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView button: SoftPopUp, context: Context) -> CGSize? {
        let size = button.intrinsicContentSize
        return CGSize(width: min(proposal.width ?? size.width, size.width), height: size.height)
    }

    func updateNSView(_ button: SoftPopUp, context: Context) {
        context.coordinator.menu = self
        let names = items.map(words)
        if button.itemTitles != names {
            button.removeAllItems()
            for name in names { button.menu?.addItem(withTitle: name, action: nil, keyEquivalent: "") }
            button.invalidateIntrinsicContentSize()
        }
        button.selectItem(at: items.firstIndex(of: selection) ?? -1)
        button.setAccessibilityLabel(label)
        button.toolTip = words(selection)
    }
}

/// Keep the remedy in the row. An error from a framework can include a dump
/// of its underlying Swift value, so use its localized explanation only.
struct ShareProblem: Equatable {
    let remedy: String
    let detail: String

    init(_ remedy: String, _ detail: String) {
        self.remedy = remedy
        self.detail = Self.explanation(detail)
    }

    static func text(for error: Error) -> String {
        (error as? PostProblem)?.message ?? (error as? EditorError)?.message ?? error.localizedDescription
    }

    init(_ remedy: String, _ error: Error) {
        let reason = Self.text(for: error)
        guard let p = error as? PostProblem else { self.init(remedy, reason); return }
        switch p.kind {
        case .keychain: self.init("Can’t open the Keychain. Unlock it and try again.", reason)
        case .network: self.init("Couldn’t reach the service. Check your network and try again.", reason)
        case .busy: self.init("The service is busy. Try again later.", reason)
        case .permission: self.init("A permission is missing. Reconnect and allow posting.", reason)
        case .signIn: self.init(Self.postingReason(reason), "")
        case .spent, .refused, .cancelled: self.init(Self.explanation(reason), "")
        }
    }

    static func postingReason(_ reason: String) -> String {
        explanation(reason).replacingOccurrences(of: "ended the sign-in. Connect again", with: "ended the sign-in. Reconnect")
            .replacingOccurrences(of: "The sign-in ended. Connect again", with: "The sign-in ended. Reconnect")
    }

    static func explanation(_ text: String) -> String {
        let message = PostProblem(.refused, text).message
        if ["Error Domain=", "Swift.", "EditorCore.EditorError", "DecodingError", "CodingKeys(", "Optional(", "Error(", "Error."].contains(where: message.contains) {
            return "Bombilla couldn’t read the response."
        }
        return message.capitalizedFirst
    }
}

struct ShareFailure: View {
    let problem: ShareProblem
    var icon = true
    @State private var showing = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            if icon { Image(systemName: "exclamationmark.triangle").foregroundStyle(Color(Theme.wrong)) }
            Text(problem.remedy).fixedSize(horizontal: false, vertical: true)
            if !problem.detail.isEmpty {
                Button("Details") { showing = true }.soft(.bare)
                    .popover(isPresented: $showing) {
                        ScrollView {
                            Text(problem.detail).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .frame(width: 320).frame(maxHeight: 220).padding(16)
                    }
            }
        }
    }
}

struct ShareToggle: NSViewRepresentable {
    @Binding var isOn: Bool

    @MainActor final class Coordinator: NSObject {
        var value: Binding<Bool>
        init(_ value: Binding<Bool>) { self.value = value }
        @objc func changed(_ button: Toggle) { value.wrappedValue = button.state == .on }
    }

    func makeCoordinator() -> Coordinator { Coordinator($isOn) }
    func makeNSView(context: Context) -> Toggle {
        Toggle(checkboxWithTitle: "Draft from previews", target: context.coordinator, action: #selector(Coordinator.changed(_:)))
    }
    func updateNSView(_ button: Toggle, context: Context) {
        button.state = isOn ? .on : .off
    }
}
