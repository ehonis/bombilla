import EditorKit
import Posting
import SwiftUI

/// What the Accounts window shows and does.
@MainActor @Observable
final class AccountsModel {
    let accounts: Accounts
    /// Shows a page in the person's browser.
    @ObservationIgnored let browse: @Sendable (URL) async -> Bool

    private(set) var list: [Account] = []
    /// Platforms whose developer app is set up, with its public id.
    private(set) var apps: [Platform: String] = [:]
    private(set) var signingIn: Platform?
    private(set) var said: [Platform: String] = [:]
    private(set) var trouble: String?
    private var task: Task<Void, Never>?

    init(_ accounts: Accounts, browse: @escaping @Sendable (URL) async -> Bool) {
        (self.accounts, self.browse) = (accounts, browse)
        reload()
    }

    func reload() {
        do {
            list = try accounts.book.accounts()
            apps = Dictionary(uniqueKeysWithValues: try Platform.allCases.compactMap { p in try accounts.book.app(p).map { (p, $0) } })
            trouble = nil
        } catch { trouble = "\(error)".capitalizedFirst }
    }

    /// Asks the platforms whether every sign-in still holds.
    func check() {
        reload()
        guard !list.isEmpty else { return }
        Task { await accounts.check(); reload() }
    }

    func connect(_ p: Platform) {
        task?.cancel()
        (signingIn, said[p]) = (p, nil)
        task = Task {
            do {
                try await accounts.connect(p, open: browse)
                NSApp.activate()
            } catch is CancellationError {} catch { said[p] = "\(error)".capitalizedFirst }
            // Cancelled at the last moment, the account may be there all the same.
            reload()
            if !Task.isCancelled { signingIn = nil }
        }
    }

    func cancel() {
        task?.cancel()
        (task, signingIn) = (nil, nil)
    }

    func save(_ p: Platform, id: String, secret: String) async -> Bool {
        do {
            try await accounts.setApp(p, id: id, secret: secret)
            said[p] = nil
            check()
            return true
        } catch { said[p] = "\(error)".capitalizedFirst; return false }
    }

    func forget(_ p: Platform) async {
        do { try await accounts.forgetApp(p); said[p] = nil } catch { said[p] = "\(error)".capitalizedFirst }
        reload()
    }

    func signOut(_ a: Account) {
        if signingIn == a.platform { cancel() }
        list.removeAll { $0.id == a.id }
        Task {
            do { said[a.platform] = try await accounts.signOut(a.id) } catch { said[a.platform] = "\(error)".capitalizedFirst }
            reload()
        }
    }
}

/// Bombilla › Accounts: where the person signs in, and sees whether each
/// account can still post.
struct AccountsView: View {
    var model: AccountsModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if let t = model.trouble { Text(t).foregroundStyle(Color(Theme.wrong)) }
                ForEach(Platform.allCases) { PlatformCard(model: model, platform: $0) }
                Text("Sign-ins are kept in this Mac's Keychain. Agents see the names here, never a key.").quiet(11).padding(.horizontal, 4)
            }
            .padding(16)
        }
        .background(Color(Theme.ground))
        .font(.system(size: 12))
        .foregroundStyle(Color(Theme.text))
    }
}

private struct PlatformCard: View {
    var model: AccountsModel
    let platform: Platform
    @State private var settingUp = false

    private var accounts: [Account] { model.list.filter { $0.platform == platform } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text(platform.name).font(.system(size: 15, weight: .semibold))
                Spacer()
                if model.apps[platform] != nil || settingUp {
                    Button(settingUp ? "Hide app setup" : "App setup") { settingUp.toggle() }.soft(.bare)
                }
                if model.signingIn == platform {
                    ProgressView().controlSize(.small)
                    Text("Waiting for your browser").quiet()
                    Button("Cancel") { model.cancel() }.soft()
                } else if model.apps[platform] == nil {
                    if !settingUp { Button("Set up") { settingUp = true }.soft(.main) }
                } else if accounts.isEmpty {
                    Button("Connect") { model.connect(platform) }.soft(.main).disabled(model.signingIn != nil)
                } else {
                    Button("Add account") { model.connect(platform) }.soft(.bare).disabled(model.signingIn != nil)
                }
            }
            ForEach(accounts) { AccountRow(model: model, account: $0) }
            if accounts.isEmpty, !settingUp {
                Text(model.apps[platform] == nil ? "Needs a free developer app of your own, once." : "Nobody is signed in.").quiet()
            }
            if let s = model.said[platform] { Text(s).foregroundStyle(Color(Theme.wrong)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
            if settingUp { SetupSteps(model: model, platform: platform) { settingUp = false } }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(Theme.pane), in: .rect(cornerRadius: Theme.paneRadius, style: .continuous))
    }
}

private struct AccountRow: View {
    var model: AccountsModel
    let account: Account

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: account.state == .connected ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(Color(account.state == .connected ? Theme.soundLight : Theme.wrong))
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(account.name).fontWeight(.medium)
                    if let h = account.handle { Text(h).quiet() }
                }
                switch account.state {
                case .connected: Text("Signed in, ready to post").quiet(11)
                case .expired: Text(account.problem ?? "The sign-in ended. Connect again").quiet(11)
                case .missingPermission: Text(account.problem ?? "A permission is missing. Connect again").quiet(11)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 12)
            if account.state != .connected { Button("Reconnect") { model.connect(account.platform) }.soft(.main).disabled(model.signingIn != nil) }
            Button("Sign out") { model.signOut(account) }.soft()
        }
    }
}

/// Making the developer app, with its key's two fields at the end.
private struct SetupSteps: View {
    var model: AccountsModel
    let platform: Platform
    let done: () -> Void
    @State private var id = ""
    @State private var secret = ""
    @State private var copied: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(platform.setup.why).quiet().fixedSize(horizontal: false, vertical: true)
            Grid(alignment: .topLeading, horizontalSpacing: 10, verticalSpacing: 10) {
                ForEach(Array(platform.setup.steps.enumerated()), id: \.offset) { i, step in
                    GridRow {
                        Text("\(i + 1)").font(Font(Theme.digits(12))).foregroundStyle(Color(Theme.quiet))
                        VStack(alignment: .leading, spacing: 5) {
                            Text(step.text).fixedSize(horizontal: false, vertical: true)
                            if let p = step.paste { Text(p).font(.system(size: 11, design: .monospaced)).foregroundStyle(Color(Theme.quiet)).textSelection(.enabled) }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        HStack(spacing: 6) {
                            if let p = step.paste {
                                Button(copied == i ? "Copied" : "Copy") {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(p, forType: .string)
                                    copied = i
                                }.soft()
                            }
                            if let l = step.link, let u = URL(string: l) { Button("Open") { NSWorkspace.shared.open(u) }.soft() }
                        }
                        .gridColumnAlignment(.trailing)
                    }
                }
            }
            HStack(spacing: 8) {
                TextField(platform.keyNames.id, text: $id).softInput()
                SecureField(platform.keyNames.secret, text: $secret).softInput()
                Button("Save") {
                    Task { if await model.save(platform, id: id, secret: secret) { secret = ""; done() } }
                }.soft(.main).disabled(id.isEmpty || secret.isEmpty)
                if model.apps[platform] != nil { Button("Remove") { Task { await model.forget(platform); id = "" } }.soft() }
            }
        }
        .onAppear { id = model.apps[platform] ?? "" }
    }
}
