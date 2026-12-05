import AppKit
import BrowserDriverKit
import LifeboatCore
import SwiftUI

/// The setup window's content: one step at a time.
public struct SetupView: View {
    let flow: SetupFlow
    let model: LifeboatModel

    public init(flow: SetupFlow, model: LifeboatModel) {
        self.flow = flow
        self.model = model
    }

    public static let size = NSSize(width: 620, height: 560)

    public var body: some View {
        ThemedRoot(spaceHex: nil, isTinted: false) {
            switch flow.step {
            case .welcome: SetupWelcome(flow: flow)
            case .browsers: SetupBrowsers(flow: flow, model: model)
            case .permission(let browser): SetupPermission(flow: flow, browser: browser)
            case .finish: SetupFinish(flow: flow)
            }
        }
    }
}

private struct SetupWelcome: View {
    let flow: SetupFlow

    var body: some View {
        WizardScaffold(symbol: "lifepreserver", title: "Welcome to Lifeboat",
                       subtitle: "Spaces, pinned tabs, a command bar and a mini window, on top of the browser you already use.") {
            VStack(alignment: .leading, spacing: LBSpacing.xl) {
                point("rectangle.split.2x1", "Your browser stays your browser",
                      "Lifeboat never shows web pages itself. It lists, opens and arranges the tabs of the browsers you connect.")
                point("lock.shield", "Everything stays on this Mac",
                      "No account, no tracking. The only thing Lifeboat asks the internet is whether there is a newer version, and you can turn that off.")
                point("hand.raised", "You decide what it may do",
                      "Lifeboat asks for each permission when you turn on the feature that needs it, and says why first.")
            }
            .padding(.horizontal, LBSpacing.xxl)
            .padding(.top, LBSpacing.l)
        } footer: {
            Spacer()
            Button("Get Started") { flow.begin() }
                .keyboardShortcut(.defaultAction)
                .controlSize(.large)
        }
    }

    private func point(_ symbol: String, _ title: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: LBSpacing.l) {
            Image(systemName: symbol).font(.system(size: 20)).foregroundStyle(.tint).frame(width: 28)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 13, weight: .semibold))
                Text(text).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

private struct SetupBrowsers: View {
    let flow: SetupFlow
    let model: LifeboatModel

    var body: some View {
        WizardScaffold(symbol: "macwindow.on.rectangle", title: "Choose the browsers to connect",
                       subtitle: "Lifeboat found these browsers on this Mac. You can change this later in Settings.") {
            ScrollView {
                BoxedGroup {
                    ForEach(Array(flow.rows.enumerated()), id: \.element.id) { index, row in
                        if index > 0 { Divider().padding(.leading, 56) }
                        SetupBrowserRowView(row: row, flow: flow,
                                            fix: { problem in Task { await model.run { try await model.performFix(for: problem) } } })
                    }
                }
                .padding(.horizontal, LBSpacing.xxl)
                NoteLine(text: "Private and Incognito windows are never listed or stored.")
                    .padding(.horizontal, LBSpacing.xxl + 2)
                    .padding(.top, LBSpacing.m)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        } footer: {
            Button("Back") { flow.back() }
            Spacer()
            Button(flow.browsersButtonTitle) { flow.continueFromBrowsers() }
                .keyboardShortcut(.defaultAction)
                .controlSize(.large)
        }
    }
}

private struct SetupBrowserRowView: View {
    let row: SetupBrowserRow
    let flow: SetupFlow
    let fix: (ConnectionProblem) -> Void

    var body: some View {
        HStack(alignment: .center, spacing: LBSpacing.l) {
            // A browser that is not installed has no icon of its own to show.
            BrowserIcon(bundleIdentifier: row.isInstalled ? row.browser.bundleIdentifier : "", side: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(row.browser.displayName).font(.system(size: 13, weight: .medium))
                Text(detail).font(.system(size: 11)).foregroundStyle(.secondary)
                if !row.profiles.isEmpty {
                    Text("Profiles: " + row.profiles.map(\.name).joined(separator: ", "))
                        .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(2)
                }
            }
            Spacer(minLength: LBSpacing.m)
            if row.isInstalled {
                Toggle("Connect \(row.browser.displayName)", isOn: chosen)
                    .toggleStyle(.switch)
                    .labelsHidden()
            } else if let problem = row.problem, let action = problem.fix {
                Button(action.title) { fix(problem) }
            }
        }
        .padding(.horizontal, LBSpacing.l)
        .padding(.vertical, LBSpacing.m + 2)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(accessibilityLabel)
    }

    private var chosen: Binding<Bool> {
        let flow = self.flow
        let id = row.id
        return Binding(get: { flow.chosen.contains(id) }, set: { flow.setChosen(id, $0) })
    }

    private var detail: String {
        guard row.isInstalled else { return "Not installed" }
        switch row.status {
        case .connected, .connectedNotRunning: return "Connected"
        case .accessDenied: return "Access was refused earlier"
        default: return row.isRunning ? "Open now" : "Not open: Lifeboat will open it to ask for access"
        }
    }

    private var accessibilityLabel: String {
        var parts = [row.browser.displayName, detail]
        if !row.profiles.isEmpty { parts.append("profiles " + row.profiles.map(\.name).joined(separator: ", ")) }
        return parts.joined(separator: ", ")
    }
}

private struct SetupPermission: View {
    let flow: SetupFlow
    let browser: BrowserID

    var body: some View {
        let row = flow.row(browser)
        let name = row?.browser.displayName ?? BrowserCatalogNames.name(of: browser)
        WizardScaffold(symbol: "hand.raised", title: "Allow Lifeboat to control \(name)",
                       subtitle: nil) {
            VStack(alignment: .leading, spacing: LBSpacing.l) {
                HStack(alignment: .top, spacing: LBSpacing.l) {
                    BrowserIcon(bundleIdentifier: row?.browser.bundleIdentifier ?? "", side: 48)
                    VStack(alignment: .leading, spacing: LBSpacing.s) {
                        // The one sentence before macOS asks (F1 requirement 2).
                        Text(flow.explanation(for: browser)).font(.system(size: 13))
                            .fixedSize(horizontal: false, vertical: true)
                        Text("macOS asks you next. Choose Allow.").font(.system(size: 12)).foregroundStyle(.secondary)
                        if let note = flow.launchNote(for: browser) {
                            NoteLine(text: note)
                        }
                    }
                }
                if case .problem(let problem)? = flow.outcomes[browser] {
                    BoxedGroup {
                        VStack(alignment: .leading, spacing: LBSpacing.m) {
                            NoteLine(text: problem.message, tone: .problem)
                            if let fix = problem.fix {
                                Button(fix.title) { Task { await flow.fix(browser) } }
                            }
                        }
                        .padding(LBSpacing.l)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                if case .failed(let message)? = flow.outcomes[browser] {
                    NoteLine(text: message, tone: .problem)
                }
                if flow.isWorking {
                    HStack(spacing: LBSpacing.s) {
                        ProgressView().controlSize(.small)
                        Text("Waiting for \(name)…").font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                }
            }
            .padding(.horizontal, LBSpacing.xxl)
            .padding(.top, LBSpacing.s)
        } footer: {
            Button(flow.outcomes[browser] == nil ? "Skip \(name)" : "Continue Without \(name)") { flow.skip(browser) }
                .disabled(flow.isWorking)
            Spacer()
            if flow.outcomes[browser] == nil {
                Button("Continue") { Task { await flow.allow(browser) } }
                    .keyboardShortcut(.defaultAction)
                    .controlSize(.large)
                    .disabled(flow.isWorking)
            } else {
                Button("Try Again") { Task { await flow.allow(browser) } }
                    .keyboardShortcut(.defaultAction)
                    .controlSize(.large)
                    .disabled(flow.isWorking)
            }
        }
    }
}

private struct SetupFinish: View {
    @Bindable var flow: SetupFlow

    var body: some View {
        WizardScaffold(symbol: "checkmark.seal", title: "Lifeboat is ready", subtitle: flow.summary) {
            VStack(alignment: .leading, spacing: LBSpacing.l) {
                BoxedGroup {
                    Toggle(isOn: $flow.startsAtLogin) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Open Lifeboat when you log in").font(.system(size: 13))
                            Text("You can change this later in Settings, General.").font(.system(size: 11)).foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .toggleStyle(.switch)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(LBSpacing.l)
                }
                if flow.offersArcImport {
                    BoxedGroup {
                        Toggle(isOn: $flow.importsArc) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Import your Arc sidebar").font(.system(size: 13))
                                Text("Lifeboat found Arc's sidebar on this Mac. You see a preview before anything is added.")
                                    .font(.system(size: 11)).foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .toggleStyle(.switch)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(LBSpacing.l)
                    }
                }
                NoteLine(text: "Lifeboat lives in the menu bar and the Dock. The life ring in the menu bar opens the sidebar, the command bar and Settings.")
                if let problem = flow.problem {
                    NoteLine(text: problem, tone: .problem)
                }
            }
            .padding(.horizontal, LBSpacing.xxl)
            .padding(.top, LBSpacing.s)
        } footer: {
            Spacer()
            Button("Finish") { Task { await flow.finish() } }
                .keyboardShortcut(.defaultAction)
                .controlSize(.large)
                .disabled(flow.isWorking)
        }
    }
}
