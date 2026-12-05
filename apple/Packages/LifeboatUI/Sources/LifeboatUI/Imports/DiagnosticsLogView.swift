import AppKit
import LifeboatCore
import SwiftUI

/// The local diagnostics log (build document X9 item 8), as text: what Lifeboat did and what went
/// wrong, with no address and no title in it. It never leaves the Mac; the user can show the file
/// in the Finder to attach it to a report themselves, or empty it.
struct DiagnosticsLogView: View {
    static let size = NSSize(width: 720, height: 480)
    let model: LifeboatModel
    @State private var text = ""
    @State private var cleared = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Kept on this Mac only and never sent anywhere. It records what Lifeboat did, never an address or a page title.")
                    .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, LBSpacing.xxl)
            .padding(.top, 34)
            .padding(.bottom, LBSpacing.l)
            ScrollView([.vertical, .horizontal]) {
                Text(text.isEmpty ? "The log is empty." : text)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(text.isEmpty ? .secondary : .primary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    .padding(10)
            }
            .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .textBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color(nsColor: .separatorColor)))
            .padding(.horizontal, LBSpacing.xxl)
            .accessibilityLabel("Log text")
            HStack {
                Button("Empty the Log") {
                    model.clearDiagnosticsLog()
                    reload()
                }
                Spacer()
                Button("Reload") { reload() }
                Button("Show in Finder") { Task { await model.run { try model.revealDiagnosticsLog() } } }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, LBSpacing.xxl)
            .padding(.top, LBSpacing.xl)
            .padding(.bottom, LBSpacing.xl + LBSpacing.xs)
        }
        .frame(minWidth: 520, minHeight: 320)
        .onAppear { reload() }
    }

    private func reload() {
        text = model.diagnosticsLogText()
    }
}
