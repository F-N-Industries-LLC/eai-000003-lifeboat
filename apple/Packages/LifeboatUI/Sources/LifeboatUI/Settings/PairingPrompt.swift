import AppKit
import LifeboatCore
import SwiftUI

/// The one-time question when an extension asks to pair (build document E6 requirement 1,
/// shared/schema/pairing-protocol.md "Handshake"): "Pair Lifeboat with its extension in Google
/// Chrome?" The Safari build is paired without a question, so it never comes here. Closing the
/// window leaves the question open in Settings, Extension Pairing.
@MainActor
public final class PairingPromptController {
    public private(set) var window: ManagedWindow?
    public private(set) var showing: UUID?
    public var activates = true

    private let model: LifeboatModel
    private let screens: ScreenGeometry
    private var loop: ObservationLoop?
    /// Questions the user closed without answering; they wait in settings instead.
    private var setAside: Set<UUID> = []

    public init(model: LifeboatModel, screens: ScreenGeometry) {
        self.model = model
        self.screens = screens
    }

    public func start() {
        loop = ObservationLoop { [weak self] in self?.sync() }
    }

    public func stop() {
        loop?.cancel()
        loop = nil
        close()
    }

    func sync() {
        let wanted = model.pairing.requests.first { !setAside.contains($0.id) }
        guard wanted?.id != showing else { return }
        close()
        guard let request = wanted else { return }
        let model = self.model
        let made = ManagedWindow(title: "Pair with the Extension", size: PairingPromptView.size, screens: screens, floats: true) {
            PairingPromptView(request: request, model: model)
        }
        made.onUserClose = { [weak self] in
            self?.setAside.insert(request.id)
            self?.window = nil
            self?.showing = nil
            self?.sync()
        }
        window = made
        showing = request.id
        made.show(activates: activates)
    }

    private func close() {
        window?.close()
        window = nil
        showing = nil
    }
}

struct PairingPromptView: View {
    static let size = NSSize(width: 440, height: 210)
    let request: PairingRequest
    let model: LifeboatModel

    var body: some View {
        ThemedRoot(spaceHex: nil, isTinted: false) {
            VStack(alignment: .leading, spacing: LBSpacing.m) {
                HStack(alignment: .top, spacing: LBSpacing.l) {
                    BrowserIcon(bundleIdentifier: BrowserCatalogNames.entry(of: request.browser)?.bundleIdentifier ?? "", side: 40)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(request.question).font(.system(size: 14, weight: .semibold))
                            .fixedSize(horizontal: false, vertical: true)
                        Text("The extension\(request.profileHint.map { " (\($0))" } ?? "") then sends Lifeboat its tab changes at once and keeps a copy of your Spaces. You are asked only this once.")
                            .font(.system(size: 12)).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
                HStack {
                    Spacer()
                    Button("Don't Pair") { Task { await model.run { try model.declinePairing(request.id) } } }
                        .keyboardShortcut(.cancelAction)
                    Button("Pair") { Task { await model.run { try model.confirmPairing(request.id) } } }
                        .keyboardShortcut(.defaultAction)
                }
            }
            .padding(.horizontal, LBSpacing.xxl)
            .padding(.top, 36)
            .padding(.bottom, LBSpacing.xl + LBSpacing.xs)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Color(nsColor: .windowBackgroundColor))
        }
    }
}
