import AppKit

/// The questions alplay asks in a window of macOS. The model only gets the answers,
/// and tests answer for the user.
@MainActor
struct Dialogs {
    /// The videos or folder to open; empty if the user cancels.
    var chooseFile: () -> [URL]
    /// Another folder, starting next to the open one so that its neighbours are in view.
    var chooseFolder: (_ current: String?) -> URL?
    /// A subtitle file for the open video; nil if the user cancels.
    var chooseSubtitles: (_ folder: String?) -> URL?
    /// A new name for a video, without its extension; nil if the user cancels.
    var askForName: (_ name: String, _ extension: String) -> String?
    /// Whether to delete a label that some videos have.
    var confirmDeletingLabel: (_ name: String, _ count: Int) -> Bool

    static let system = Dialogs(
        chooseFile: {
            let panel = NSOpenPanel()
            panel.canChooseDirectories = true
            panel.allowedContentTypes = VideoFiles.types
            panel.message = String(localized: "Choose a video or a folder")
            return panel.runModal() == .OK ? panel.urls : []
        },
        chooseFolder: { current in
            let panel = NSOpenPanel()
            panel.canChooseFiles = false
            panel.canChooseDirectories = true
            panel.message = String(localized: "Choose the folder whose videos you want to see")
            if let current { panel.directoryURL = URL(fileURLWithPath: current.folderPath) }
            return panel.runModal() == .OK ? panel.url : nil
        },
        chooseSubtitles: { folder in
            let panel = NSOpenPanel()
            panel.allowedContentTypes = VideoFiles.subtitleTypes
            panel.message = String(localized: "Choose a subtitle file")
            if let folder { panel.directoryURL = URL(fileURLWithPath: folder) }
            return panel.runModal() == .OK ? panel.url : nil
        },
        askForName: { name, ext in
            let field = NSTextField(string: name)
            field.frame = NSRect(x: 0, y: 0, width: 260, height: 24)
            let alert = NSAlert()
            alert.messageText = String(localized: "Rename the video")
            alert.informativeText = String(localized: "The extension stays the same: .\(ext)")
            alert.accessoryView = field
            alert.addButton(withTitle: String(localized: "Rename"))
            alert.addButton(withTitle: String(localized: "Cancel"))
            alert.window.initialFirstResponder = field
            return alert.runModal() == .alertFirstButtonReturn ? field.stringValue : nil
        },
        confirmDeletingLabel: { name, count in
            let alert = NSAlert()
            alert.messageText = String(localized: "Delete the label “\(name)”?")
            alert.informativeText = String(localized: "It is removed from \(count) video(s). The videos are not deleted.")
            alert.addButton(withTitle: String(localized: "Delete Label")).hasDestructiveAction = true
            alert.addButton(withTitle: String(localized: "Cancel"))
            return alert.runModal() == .alertFirstButtonReturn
        }
    )
}
