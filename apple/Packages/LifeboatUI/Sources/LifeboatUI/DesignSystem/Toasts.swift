import LifeboatCore
import Observation
import SwiftUI

/// Runs `read` now and again every time something it read from an `@Observable` object changes.
/// The app's window controllers use it to follow the model without the model knowing about them.
@MainActor
public final class ObservationLoop {
    private let read: @MainActor () -> Void
    private var isCancelled = false

    public init(_ read: @escaping @MainActor () -> Void) {
        self.read = read
        run()
    }

    private func run() {
        guard !isCancelled else { return }
        withObservationTracking {
            read()
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.run() }
        }
    }

    public func cancel() { isCancelled = true }
}

/// One short message at the bottom of the sidebar, with at most one action.
public struct Toast: Identifiable, Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        /// Something was done and can be undone.
        case undo
        /// Something went wrong.
        case error
        case info
    }

    public var id: String
    public var kind: Kind
    public var message: String
    public var actionTitle: String?
    /// When the toast goes away by itself.
    public var expiresAt: Date

    public init(id: String, kind: Kind, message: String, actionTitle: String? = nil, expiresAt: Date) {
        self.id = id
        self.kind = kind
        self.message = message
        self.actionTitle = actionTitle
        self.expiresAt = expiresAt
    }
}

/// Decides which toast is showing. It follows the model: a destructive action that can be undone
/// gets a toast with Undo (deleting a Space keeps it for the full ten seconds the undo lasts), and
/// an error gets a toast that says what went wrong.
@MainActor
@Observable
public final class ToastCenter {
    public private(set) var current: Toast?

    /// How long a toast stays when the action behind it has no time limit of its own.
    public static let standardDuration: TimeInterval = 6

    @ObservationIgnored private let model: LifeboatModel
    @ObservationIgnored private let clock: @Sendable () -> Date
    @ObservationIgnored private var loop: ObservationLoop?
    @ObservationIgnored private var lastOfferID: UUID?
    @ObservationIgnored private var lastError: String?
    @ObservationIgnored private var expiry: Task<Void, Never>?

    public init(model: LifeboatModel, clock: (@Sendable () -> Date)? = nil) {
        self.model = model
        self.clock = clock ?? model.store.clock
        lastOfferID = model.undoOffer?.id
        loop = ObservationLoop { [weak self] in self?.sync() }
    }

    /// Brings the toast in line with the model. Called by itself whenever the model changes.
    public func sync() {
        let offer = model.undoOffer
        let error = model.lastError
        if let error, error != lastError {
            lastError = error
            show(Toast(id: "error:\(error)", kind: .error, message: error,
                       expiresAt: clock().addingTimeInterval(Self.standardDuration * 1.5)))
            return
        }
        if error == nil { lastError = nil }
        if let offer, offer.id != lastOfferID {
            lastOfferID = offer.id
            if offer.expiresAt != nil || ToastCenter.deservesToast(offer.title) {
                show(Toast(id: offer.id.uuidString, kind: .undo, message: ToastCenter.pastTense(offer.title),
                           actionTitle: "Undo",
                           expiresAt: offer.expiresAt ?? clock().addingTimeInterval(Self.standardDuration)))
            }
            return
        }
        if offer == nil { lastOfferID = nil }
        // The undo behind the toast is gone (undone elsewhere, or expired): the toast goes too.
        if let current, current.kind == .undo, current.id != offer?.id.uuidString { dismiss() }
    }

    /// Shows a message of the app's own.
    public func show(_ toast: Toast) {
        current = toast
        expiry?.cancel()
        let wait = max(0.05, toast.expiresAt.timeIntervalSince(clock()))
        let id = toast.id
        expiry = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.expire(id)
        }
    }

    /// Says more exactly what the action behind the showing Undo toast did ("Archived 9 open
    /// tabs" for Clear). Does nothing when no Undo toast is showing.
    public func describeCurrentUndo(as message: String) {
        guard var toast = current, toast.kind == .undo else { return }
        toast.message = message
        current = toast
    }

    public func show(message: String, kind: Toast.Kind = .info) {
        show(Toast(id: UUID().uuidString, kind: kind, message: message,
                   expiresAt: clock().addingTimeInterval(Self.standardDuration)))
    }

    /// The toast's time is up: it goes, and an undo that has run out is dropped from the model.
    public func expire(_ id: String) {
        guard current?.id == id else { return }
        let wasError = current?.kind == .error
        current = nil
        model.expireUndoOffers()
        if wasError { model.dismissError() }
    }

    public func dismiss() {
        expiry?.cancel()
        if current?.kind == .error { model.dismissError() }
        current = nil
    }

    /// The toast's button was pressed.
    public func performAction() async {
        guard let toast = current else { return }
        expiry?.cancel()
        current = nil
        if toast.kind == .undo {
            await model.run { _ = try await self.model.undo() }
        }
    }

    /// Small edits (a rename, a move) can be undone from the menu and do not need a toast.
    static func deservesToast(_ title: String) -> Bool {
        ["Delete", "Unpin", "Clear", "Close", "Import", "Archive"].contains { title.hasPrefix($0) }
    }

    /// "Delete Space “Work”" reads as "Deleted Space “Work”" once it has happened.
    static func pastTense(_ title: String) -> String {
        let verbs = [
            "Delete": "Deleted", "Unpin": "Unpinned", "Pin": "Pinned", "Move": "Moved", "Rename": "Renamed",
            "Create": "Created", "Add": "Added", "Change": "Changed", "Reorder": "Reordered",
            "Import": "Imported", "Clear": "Cleared", "Close": "Closed", "Archive": "Archived",
        ]
        guard let space = title.firstIndex(where: { $0 == " " }) ?? Optional(title.endIndex) else { return title }
        let verb = String(title[..<space])
        guard let past = verbs[verb] else { return title }
        return past + title[space...]
    }
}

/// The toast as drawn: the message and its one button.
public struct ToastView: View {
    public var toast: Toast
    public var onAction: () -> Void
    public var onDismiss: () -> Void

    @Environment(\.lbTheme) private var theme
    @Environment(\.lbType) private var type

    public init(toast: Toast, onAction: @escaping () -> Void, onDismiss: @escaping () -> Void) {
        self.toast = toast
        self.onAction = onAction
        self.onDismiss = onDismiss
    }

    public var body: some View {
        // A toast is the one dark surface in a light sidebar and the one light surface in a dark one.
        let fill = theme.isDark ? RGB(hex: "#F2F1EF")! : RGB(hex: "#26272B")!
        let ink = theme.isDark ? RGB(hex: "#1B1B1F")! : RGB.white
        HStack(spacing: LBSpacing.m) {
            if toast.kind == .error {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle((theme.isDark ? RGB(hex: "#B26A00")! : RGB(hex: "#F5B544")!).color)
                    .accessibilityHidden(true)
            }
            Text(toast.message)
                .font(type.row)
                .foregroundStyle(ink.color)
                .lineLimit(toast.kind == .error ? 4 : 2)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: LBSpacing.xs)
            if let actionTitle = toast.actionTitle {
                Button(action: onAction) {
                    Text(actionTitle)
                        .font(type.row.weight(.semibold))
                        .foregroundStyle(ink.color)
                        .padding(.horizontal, LBSpacing.m)
                        .padding(.vertical, LBSpacing.xs)
                        .background(Capsule(style: .continuous).fill(ink.color(opacity: 0.16)))
                }
                .buttonStyle(.plain)
                .accessibilityHint("Reverses the last action")
            } else {
                Button(action: onDismiss) {
                    Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(ink.color(opacity: 0.7))
                        .frame(width: 18, height: 18)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Dismiss")
            }
        }
        .padding(.leading, LBSpacing.l)
        .padding(.trailing, LBSpacing.s)
        .padding(.vertical, LBSpacing.s)
        .background(RoundedRectangle(cornerRadius: LBRadius.card, style: .continuous).fill(fill.color))
        .overlay(RoundedRectangle(cornerRadius: LBRadius.card, style: .continuous)
            .strokeBorder(ink.color(opacity: theme.isHighContrast ? 0.6 : 0.08), lineWidth: 1))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(toast.message)
        .accessibilityAddTraits(.updatesFrequently)
    }
}
