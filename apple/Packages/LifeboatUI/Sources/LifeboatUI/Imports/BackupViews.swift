import LifeboatCore
import SwiftUI

/// Importing a backup file (F9): choose the file, choose Merge or Replace, read the preview of
/// what will change, then apply. A file from a newer version is refused with a clear message, and
/// a refused or failed import changes nothing.
public struct BackupImportView: View {
    let model: LifeboatModel
    let imports: ImportCoordinator

    public init(model: LifeboatModel, imports: ImportCoordinator) {
        self.model = model
        self.imports = imports
    }

    public static let size = NSSize(width: 600, height: 520)

    public var body: some View {
        ThemedRoot(spaceHex: nil, isTinted: false) {
            switch model.backupImport {
            case .idle:
                WizardScaffold(symbol: "externaldrive.badge.plus", title: "Import a backup",
                               subtitle: "A Lifeboat backup from this Mac, another Mac, Windows or the browser extension.") {
                    VStack(alignment: .leading, spacing: LBSpacing.l) {
                        NoteLine(text: "You choose Merge or Replace and see what will change before anything is applied.")
                        if !model.dailyBackups.isEmpty {
                            NoteLine(text: "Lifeboat also keeps a backup of each day, the last 7 days. Settings, Backup lists them.")
                        }
                    }
                    .padding(.horizontal, LBSpacing.xxl)
                    .padding(.top, LBSpacing.s)
                } footer: {
                    Button("Cancel") { imports.closeBackupImport() }.keyboardShortcut(.cancelAction)
                    Spacer()
                    Button("Choose File…") { Task { await imports.chooseBackupFile() } }
                        .keyboardShortcut(.defaultAction).disabled(imports.isBusy)
                }
            case .preview(let preview):
                BackupPreviewScreen(preview: preview, model: model, imports: imports)
            case .finished(let preview):
                WizardScaffold(symbol: "checkmark.circle", title: "Backup imported",
                               subtitle: preview.mode == .replace ? "Lifeboat now holds what the file held." : "The file was merged with what was here.") {
                    VStack(alignment: .leading, spacing: LBSpacing.s) {
                        ForEach(preview.lines, id: \.self) { NoteLine(text: $0) }
                        NoteLine(text: "Undo in the Edit menu takes the whole import back.")
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, LBSpacing.xxl)
                } footer: {
                    Spacer()
                    Button("Done") { imports.closeBackupImport() }.keyboardShortcut(.defaultAction)
                }
            case .failed(let message, _):
                ImportFailedScreen(title: "The backup could not be imported", message: message,
                                   chooseTitle: "Choose Another File…", choose: { Task { await imports.chooseBackupFile() } },
                                   close: { imports.closeBackupImport() })
            }
        }
    }
}

private struct BackupPreviewScreen: View {
    let preview: ImportPreview
    let model: LifeboatModel
    let imports: ImportCoordinator

    var body: some View {
        WizardScaffold(symbol: "externaldrive.badge.plus", title: "Import a backup",
                       subtitle: "The file holds \(describe(preview.file)).") {
            VStack(alignment: .leading, spacing: LBSpacing.l) {
                Picker("How", selection: Binding(get: { preview.mode }, set: { model.setBackupImportMode($0) })) {
                    Text("Merge").tag(ImportMode.merge)
                    Text("Replace").tag(ImportMode.replace)
                }
                .pickerStyle(.segmented)
                .fixedSize()
                Text(preview.mode == .merge
                     ? "Merge keeps what is here and adds or updates what the file has. An item on both sides appears once."
                     : "Replace makes Lifeboat on this Mac hold exactly what the file holds. Open tabs stay open.")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                BoxedGroup {
                    VStack(alignment: .leading, spacing: LBSpacing.s) {
                        ForEach(preview.lines, id: \.self) { line in
                            Text(line).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(LBSpacing.l)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, LBSpacing.xxl)
        } footer: {
            Button("Cancel") { imports.closeBackupImport() }.keyboardShortcut(.cancelAction)
            Spacer()
            Button(preview.mode == .merge ? "Merge" : "Replace") { Task { await imports.confirmBackupImport() } }
                .keyboardShortcut(.defaultAction)
        }
    }

    private func describe(_ counts: RecordCounts) -> String {
        [ImportWords.plural(counts.spaces, "Space", "Spaces"),
         ImportWords.plural(counts.pins + counts.splitPairs, "pinned item", "pinned items"),
         ImportWords.plural(counts.rules, "routing rule", "routing rules")].joined(separator: ", ")
    }
}

/// Exporting a backup file (F9 requirement 1): with or without the archive.
public struct BackupExportView: View {
    let model: LifeboatModel
    @Bindable var imports: ImportCoordinator

    public init(model: LifeboatModel, imports: ImportCoordinator) {
        self.model = model
        self.imports = imports
    }

    public static let size = NSSize(width: 560, height: 420)

    public var body: some View {
        ThemedRoot(spaceHex: nil, isTinted: false) {
            WizardScaffold(symbol: "externaldrive.badge.checkmark", title: "Export a backup",
                           subtitle: "One file with your Spaces, favorites, pinned tabs, folders, routing rules and settings. It opens in Lifeboat on any Mac, on Windows and in the browser extension.") {
                VStack(alignment: .leading, spacing: LBSpacing.l) {
                    Toggle("Include the archive", isOn: $imports.exportIncludesArchive)
                        .toggleStyle(.checkbox)
                    Text("The archive holds the titles and addresses of closed tabs. Leave it out to keep the file small and private.")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if let url = imports.exportedFile {
                        HStack(spacing: LBSpacing.m) {
                            NoteLine(text: "Exported \(url.lastPathComponent).", tone: .success)
                            Button("Show in Finder") { imports.revealExport() }.buttonStyle(.link)
                        }
                    }
                    if let problem = imports.exportProblem { NoteLine(text: problem, tone: .problem) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, LBSpacing.xxl)
            } footer: {
                Button(imports.exportedFile == nil ? "Cancel" : "Close") { imports.closeExport() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Export…") { Task { await imports.export() } }
                    .keyboardShortcut(.defaultAction).disabled(imports.isBusy)
            }
        }
    }
}
