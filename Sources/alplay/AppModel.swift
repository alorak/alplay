import AppKit
import Observation

/// What is open, which list the arrow keys walk through, and the commands.
@MainActor @Observable
final class AppModel {
    enum Tab: Int, CaseIterable { case folder, star, label }

    let library: Library
    @ObservationIgnored let canvas = CanvasView()
    var player: Player { canvas.player }
    @ObservationIgnored let undo = UndoManager()
    @ObservationIgnored var pasteboard = NSPasteboard.general

    private(set) var current: String?
    private(set) var folder: String?
    private(set) var folderItems: [String] = []
    /// macOS did not let us list the folder; only the opened video is shown.
    private(set) var isFolderBlocked = false
    private(set) var isUnreadable = false
    /// It is unreadable because macOS protects its folder.
    private(set) var isVideoBlocked = false
    /// Replaced in tests, which cannot take a permission away.
    @ObservationIgnored var lister: @Sendable (String) throws -> [String] = { try VideoFiles.list(folder: $0) }
    /// The windows that ask the user something. Replaced in tests.
    @ObservationIgnored var dialogs = Dialogs.system
    private(set) var notice: String?

    var tab = Tab.folder { didSet { if tab != oldValue { listChanged() } } }
    /// Nil shows every video that has a label.
    var labelFilter: String? { didSet { if labelFilter != oldValue { listChanged() } } }
    /// The list itself is shown instead of one of its videos.
    private(set) var isBrowsing = false { didSet { player.cover(isBrowsing) } }
    /// The video marked with the keys while browsing.
    private(set) var browsed: String?
    /// Videos picked with ⌘ or ⇧ in the grid. The commands act on all of them.
    private(set) var selection: Set<String> = []
    /// Where a ⇧ range starts.
    @ObservationIgnored private var selectionAnchor: String?
    /// The width of a cell of the grid; ⌘+ and ⌘- change it while browsing.
    var gridWidth: Double = AppModel.storedGridWidth {
        didSet { UserDefaults.standard.set(gridWidth, forKey: "grid.size") }
    }
    static let gridWidths: [Double] = [132, 172, 212, 272, 352]
    @ObservationIgnored private let watcher = FolderWatcher()
    @ObservationIgnored private var isFolderRefreshDue = false
    @ObservationIgnored var browseColumns = 1
    /// Folders and the lists of stars and labels each keep their own order.
    private var folderSort = ListSort(stored: UserDefaults.standard.string(forKey: "sort.folder")) ?? ListSort(.name)
    private var markedSort = ListSort(stored: UserDefaults.standard.string(forKey: "sort.marked")) ?? ListSort(.added)
    private var info: [String: ListSort.FileInfo] = [:] { didSet { filesVersion &+= 1 } }
    /// Starred or labelled videos whose files are gone: to the Trash in Finder, or on a
    /// disk that is not connected. They keep their stars and labels but are not listed.
    private(set) var missing: Set<String> = [] { didSet { filesVersion &+= 1 } }
    /// Changes with `info` and `missing`, so that the list of stars or labels is sorted again.
    private var filesVersion = 0
    @ObservationIgnored private var markedCache: (key: MarkedKey, items: [String])?
    var isFullScreen = false { didSet { canvas.isBare = isFullScreen; pointerMoved() } }
    /// The controls lie over the video in full screen, and go when the mouse rests.
    private(set) var showsControls = true
    /// The mouse is on the controls, so they stay.
    @ObservationIgnored var isOverControls = false
    @ObservationIgnored private var hidingControls: Task<Void, Never>?
    /// At the end of a video the next one of the list starts.
    var playsNext = UserDefaults.standard.bool(forKey: "plays.next") {
        didSet { UserDefaults.standard.set(playsNext, forKey: "plays.next") }
    }
    var isLabelPickerOpen = false { didSet { if !isLabelPickerOpen { isNamingLabel = false } } }
    var isAboutOpen = false
    /// The video whose details are shown. Any key but ⌘C closes them.
    private(set) var infoPath: String?
    /// The details at the side, following the video.
    var showsInfoSidebar = UserDefaults.standard.bool(forKey: "info.sidebar") {
        didSet { UserDefaults.standard.set(showsInfoSidebar, forKey: "info.sidebar") }
    }
    /// The label picker shows the form for a new label.
    var isNamingLabel = false
    var showsSidebar = UserDefaults.standard.object(forKey: "sidebar") as? Bool ?? true {
        didSet { UserDefaults.standard.set(showsSidebar, forKey: "sidebar") }
    }

    /// Where the current video was in the list when it was last there.
    @ObservationIgnored private var anchor = 0
    @ObservationIgnored private var noticeCount = 0

    init(library: Library) {
        self.library = library
        canvas.menu = VideoMenu(model: self) { [weak self] in self?.current.map { [$0] } ?? [] }
        canvas.onStep = { [weak self] in self?.step($0) }
        canvas.onClick = { [weak self] in self?.player.togglePlaying() }
        canvas.onDoubleClick = { [weak self] in self?.toggleFullScreen() }
        canvas.onPointer = { [weak self] in self?.pointerMoved() }
        player.onEnd = { [weak self] in self?.ended() }
        player.onLoad = { [weak self] isReadable in
            guard let self else { return }
            self.isUnreadable = !isReadable
            if !isReadable { self.canvas.hideVideo() }
            self.isVideoBlocked = !isReadable && self.current.map { Permission.isMissing(for: $0) } ?? false
        }
    }

    /// The open file is a song. Known from its name while it opens, so that the window does not jump.
    var showsSound: Bool {
        guard let current, !isUnreadable else { return false }
        return player.isLoaded ? player.isSoundOnly || (player.tracks.isEmpty && VideoFiles.isSound(current)) : VideoFiles.isSound(current)
    }

    /// The videos of the open tab.
    var items: [String] { tab == .folder ? folderItems : marked }

    private struct MarkedKey: Equatable {
        var tab: Tab, label: String?, sort: ListSort, library: Int, files: Int
    }

    /// The videos with a star or a label. They are sorted again only after a change,
    /// not each time the window asks for them.
    private var marked: [String] {
        let key = MarkedKey(tab: tab, label: tab == .label ? labelFilter : nil, sort: markedSort,
                            library: library.version, files: filesVersion)
        if let markedCache, markedCache.key == key { return markedCache.items }
        let paths = tab == .star ? library.starred : library.labelled(labelFilter)
        let items = markedSort.apply(to: paths.filter { !missing.contains($0) }, info: info)
        markedCache = (key, items)
        return items
    }

    /// For the tabs and the label rows of the sidebar.
    var starredCount: Int { library.starred.count { !missing.contains($0) } }

    func labelledCount(_ label: String?) -> Int { library.labelled(label).count { !missing.contains($0) } }

    /// The video that the star, label and file commands act on.
    var subject: String? { isBrowsing ? browsed : current }

    /// All videos that the commands act on: the selection in the grid, or the subject alone.
    var subjects: [String] {
        if isBrowsing, !selection.isEmpty { return items.filter { selection.contains($0) } }
        return subject.map { [$0] } ?? []
    }

    /// What a right-click on a thumbnail acts on: the selection it is part of, or the video alone.
    func menuTargets(for path: String) -> [String] {
        isBrowsing && selection.contains(path) ? subjects : [path]
    }

    // MARK: Selecting

    /// ⌘-click: adds a video to the selection or takes it out.
    func toggleSelection(_ path: String) {
        if selection.isEmpty, let browsed, browsed != path { selection.insert(browsed) }
        if selection.remove(path) == nil { selection.insert(path) }
        browsed = path
        selectionAnchor = path
    }

    /// ⇧-click or ⇧ with the arrows: everything from where the selection started up to here.
    func extendSelection(to path: String) {
        let items = items
        let anchor = selectionAnchor ?? browsed ?? path
        guard let from = items.firstIndex(of: anchor), let to = items.firstIndex(of: path) else { return }
        selection = Set(items[min(from, to)...max(from, to)])
        selectionAnchor = anchor
        browsed = path
    }

    func selectAll() {
        guard isBrowsing else { return }
        selection = Set(items)
        selectionAnchor = browsed ?? items.first
    }

    func clearSelection() {
        if !selection.isEmpty { selection = [] }
        selectionAnchor = nil
    }

    // MARK: Grid size

    private static var storedGridWidth: Double {
        let stored = UserDefaults.standard.double(forKey: "grid.size")
        return gridWidths.contains(stored) ? stored : 212
    }

    /// One size larger (1) or smaller (-1).
    func resizeGrid(by step: Int) {
        let widths = Self.gridWidths
        let index = widths.firstIndex(of: gridWidth) ?? 2
        gridWidth = widths[min(widths.count - 1, max(0, index + step))]
    }

    func resetGrid() { gridWidth = 212 }

    // MARK: Sorting

    /// The open list is a folder that macOS keeps from us.
    var isListBlocked: Bool { tab == .folder && isFolderBlocked && folderItems.isEmpty }

    var sort: ListSort {
        get { tab == .folder ? folderSort : markedSort }
        set {
            if tab == .folder {
                folderSort = newValue
                folderItems = newValue.apply(to: folderItems, info: info)
                // The durations are read only for this order.
                if newValue.key == .duration { refreshFolder() }
            } else {
                markedSort = newValue
                refreshMarked()
            }
            UserDefaults.standard.set(newValue.stored, forKey: tab == .folder ? "sort.folder" : "sort.marked")
            settle()
        }
    }

    /// The orders that make sense for the open tab.
    var sortKeys: [ListSort.Key] { ListSort.Key.allCases.filter { $0 != .added || tab != .folder } }

    /// Reads the dates and sizes of the videos with a star or a label, and which are gone.
    /// The task lets tests wait for it.
    @discardableResult
    func refreshMarked() -> Task<Void, Never> {
        let paths = Array(library.entries.keys), durations = markedSort.key == .duration, known = info
        return Task {
            let (found, gone) = await Task.detached(priority: .userInitiated) {
                (ListSort.info(of: paths, durations: durations, known: known), VideoFiles.missing(paths))
            }.value
            add(found)
            if gone != missing { missing = gone }
            settle()
        }
    }

    private func add(_ found: [String: ListSort.FileInfo]) {
        let all = info.merging(found) { old, new in new.keeping(old) }
        if all != info { info = all }
    }

    // MARK: Browsing

    func openTab(_ tab: Tab) {
        self.tab = tab
        switch tab {
        case .folder: if current == nil, !folderItems.isEmpty || isFolderBlocked { browse() } else { isBrowsing = false }
        // With nothing to show, the open video stays, ready for its first star or label.
        case .star, .label: if !items.isEmpty || (tab == .label && labelFilter != nil) { browse() }
        }
    }

    /// Opens a label like a folder; nil opens all labelled videos.
    func openLabel(_ id: String?) {
        tab = .label
        labelFilter = id
        browse()
    }

    func browse() {
        guard isBrowsing || current != nil || !items.isEmpty || tab == .label || isFolderBlocked else { return }
        browsed = current.flatMap { items.contains($0) ? $0 : nil }
        isLabelPickerOpen = false
        isBrowsing = true
    }

    /// Escape: from a video up to its list, and back. A selection goes first.
    func toggleBrowsing() {
        if isBrowsing, !selection.isEmpty { return clearSelection() }
        if !isBrowsing { browse() } else if current != nil { isBrowsing = false }
    }

    /// With `extending`, as with ⇧, the selection grows up to the new place.
    func moveInList(columns: Int = 0, rows: Int = 0, extending: Bool = false) {
        let items = items
        if extending, selectionAnchor == nil { selectionAnchor = browsed }
        if let browsed, let index = items.firstIndex(of: browsed) {
            let target = index + columns + rows * browseColumns
            if items.indices.contains(target) { self.browsed = items[target] }
            else if rows > 0, index / browseColumns < (items.count - 1) / browseColumns { self.browsed = items.last }
        } else {
            browsed = items.first
        }
        if extending, let browsed { extendSelection(to: browsed) }
    }

    // MARK: Opening

    func open(_ urls: [URL], asGrid: Bool = false) {
        if let subtitles = urls.first(where: { VideoFiles.isSubtitle($0.path) }), current != nil, !isBrowsing {
            return player.addSubtitles(subtitles.filePath)
        }
        let videos = urls.filter(\.isFileURL).map(\.filePath)
            .filter { VideoFiles.isPlayable($0) && FileManager.default.fileExists(atPath: $0) }
        if videos.count > 1 { return openSeveral(videos) }
        guard let url = urls.first(where: \.isFileURL) else { return }
        let path = url.filePath
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) else {
            return say(String(localized: "File not found."))
        }
        if isDirectory.boolValue {
            Task {
                let found: Listing
                do { found = try await list(path) } catch where Permission.isMissing(error) {
                    return showBlockedFolder(path)
                } catch { return say(error.localizedDescription) }
                guard let first = folderSort.apply(to: found.paths, info: found.info).first else {
                    return say(String(localized: "There are no videos or music in this folder."))
                }
                tab = .folder
                select(first)
                if asGrid { browse() }
            }
        } else if VideoFiles.isPlayable(path) {
            tab = .folder
            select(path)
        } else {
            say(String(localized: "alplay only opens videos and music."))
        }
    }

    /// Several videos from Finder: their folder as a grid, with them selected.
    private func openSeveral(_ videos: [String]) {
        let first = videos[0]
        let here = videos.filter { $0.folderPath == first.folderPath }
        tab = .folder
        select(first)
        browse()
        selection = Set(here)
        selectionAnchor = first
        browsed = first
        let count = videos.count - here.count
        if count > 0 { say(String(localized: "\(count) files in other folders were left out")) }
    }

    func chooseFile() {
        let urls = dialogs.chooseFile()
        if !urls.isEmpty { open(urls) }
    }

    /// Opens another folder the way this one is shown: as a grid, or at its first video.
    func chooseFolder() {
        guard let url = dialogs.chooseFolder(folder) else { return }
        open([url], asGrid: isBrowsing)
    }

    /// Opens a video of the list.
    func select(_ path: String) {
        isBrowsing = false
        clearSelection()
        load(path)
    }

    func load(_ path: String) {
        if path != current { rememberPosition() }
        show(path)
        canvas.show(path, turns: library.rotation(of: path), from: library.position(of: path))
        pointerMoved()
    }

    /// The open video has a new name or folder, and plays on.
    private func follow(to path: String) {
        show(path)
        canvas.renamed(to: path)
    }

    private func show(_ path: String) {
        current = path
        isUnreadable = false
        if folder != path.folderPath {
            folder = path.folderPath
            folderItems = [path]
            isFolderBlocked = false
            clearSelection()
            watchFolder()
            refreshFolder()
        }
        settle()
    }

    /// The list follows files added, removed or renamed in Finder.
    private func watchFolder() {
        watcher.watch(folder) { [weak self] in self?.folderChanged() }
    }

    /// Several changes in a row are read at once.
    private func folderChanged() {
        guard !isFolderRefreshDue else { return }
        isFolderRefreshDue = true
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard let self else { return }
            self.isFolderRefreshDue = false
            self.refreshFolder()
            self.refreshMarked()
        }
    }

    /// The user is back in alplay, perhaps from Finder or System Settings.
    func refresh() {
        if isVideoBlocked, let current { load(current) }
        refreshFolder()
        refreshMarked()
        followMovedFiles()
    }

    /// Reads the folder again, for files that were added or removed meanwhile.
    @discardableResult
    func refreshFolder() -> Task<Void, Never>? {
        guard let folder else { return nil }
        return Task {
            var found: Listing?, isBlocked = false
            do { found = try await list(folder) } catch { isBlocked = Permission.isMissing(error) }
            guard folder == self.folder else { return }
            isFolderBlocked = isBlocked
            if let found { add(found.info) }
            let items = folderSort.apply(to: found?.paths ?? current.map { [$0] } ?? [], info: info)
            if items != folderItems { folderItems = items }
            settle()
        }
    }

    func followMovedFiles() {
        Task {
            let moved = await library.followMovedFiles()
            if let current, let new = moved[current] { follow(to: new) }
        }
    }

    /// Opens the folder without a video; the grid then says what is missing.
    private func showBlockedFolder(_ path: String) {
        close()
        folder = path
        folderItems = []
        isFolderBlocked = true
        clearSelection()
        watchFolder()
        tab = .folder
        browse()
    }

    private typealias Listing = (paths: [String], info: [String: ListSort.FileInfo])

    private func list(_ folder: String) async throws -> Listing {
        let lister = lister, durations = folderSort.key == .duration, known = info
        return try await Task.detached(priority: .userInitiated) {
            let paths = try lister(folder)
            return (paths, ListSort.info(of: paths, durations: durations, known: known))
        }.value
    }

    // MARK: Moving

    func canStep(_ step: Int) -> Bool { !isBrowsing && target(step) != nil }

    func step(_ step: Int) { if !isBrowsing, let path = target(step) { select(path) } }

    func goToEnd(first: Bool) {
        guard let path = first ? items.first : items.last else { return }
        if isBrowsing { browsed = path } else { select(path) }
    }

    func target(_ step: Int) -> String? {
        VideoFiles.neighbor(of: current, in: items, anchor: anchor, step: step)
    }

    private func listChanged() {
        anchor = 0
        clearSelection()
        settle()
    }

    /// Remembers the place in the list.
    func settle() {
        let items = items
        if let current, let index = items.firstIndex(of: current) { anchor = index }
    }

    // MARK: Playing

    /// Where the open video is left, so that it goes on from there the next time.
    /// Near its start or its end it begins again, and so does a song.
    func rememberPosition() {
        guard let current, player.isLoaded else { return }
        let position = player.position, isMiddle = position > 10 && position < player.duration - 10 && !player.isEnded
            && (!player.isSoundOnly || player.duration > 600)
        library.setPosition(isMiddle ? position.rounded() : nil, of: current)
    }

    private func ended() {
        pointerMoved()
        if playsNext, canStep(1) { step(1) }
    }

    func toggleFullScreen() { canvas.window?.toggleFullScreen(nil) }

    /// Shows the controls in full screen, and hides them with the mouse after a while.
    func pointerMoved() {
        if !showsControls { showsControls = true }
        hidingControls?.cancel()
        guard isFullScreen else { return }
        hidingControls = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2.5))
            guard !Task.isCancelled, let self, self.isFullScreen, self.player.isPlaying, !self.player.isEnded,
                  !self.isOverControls, self.player.scrubbed == nil else { return }
            self.showsControls = false
            NSCursor.setHiddenUntilMouseMoves(true)
        }
    }

    func nextSubtitles() {
        guard !player.tracks(.sub).isEmpty else { return say(String(localized: "There are no subtitles")) }
        let name = player.nextSubtitles()?.name ?? String(localized: "Off")
        say(String(localized: "Subtitles: \(name)"))
    }

    func chooseSubtitles() {
        if let url = dialogs.chooseSubtitles(current?.folderPath) { player.addSubtitles(url.filePath) }
    }

    func changeSpeed(by step: Int) {
        player.changeSpeed(by: step)
        let name = SpeedMenu.name(player.speed)
        say(String(localized: "Speed: \(name)"))
    }

    func changeVolume(by step: Double) {
        player.setVolume(player.volume + step)
        let number = Int(player.volume)
        say(String(localized: "Volume: \(number)"))
    }

    // MARK: Details

    /// Over the window; with the details at the side, the video is marked there instead.
    func showInfo(_ path: String) {
        isLabelPickerOpen = false
        guard showsInfoSidebar else { return infoPath = path }
        if isBrowsing { browsed = path } else if path != current { select(path) }
    }

    /// From over the window to the side.
    func pinInfo() {
        infoPath = nil
        showsInfoSidebar = true
    }

    func closeInfo() { infoPath = nil }

    func close() {
        rememberPosition()
        current = nil
        canvas.show(nil)
    }

    // MARK: Changes to the files

    /// After a file was renamed: it keeps its place, its details and its selection.
    func renamed(_ old: String, to new: String) {
        info[new] = info.removeValue(forKey: old)
        if let index = folderItems.firstIndex(of: old) {
            folderItems[index] = new
            folderItems = folderSort.apply(to: folderItems, info: info)
        }
        if selection.remove(old) != nil { selection.insert(new) }
        if selectionAnchor == old { selectionAnchor = new }
        if browsed == old { browsed = new }
        if current == old { follow(to: new) }
    }

    /// After files went to the Trash: forgets their marks, which it returns for undo.
    /// The grid marks the video after them, and the canvas moves on to one, or closes.
    func removed(_ paths: [String]) -> [Library.Entry?] {
        let gone = Set(paths), before = items
        if let current, gone.contains(current) { rememberPosition() }
        let next = current.flatMap { current in
            before.firstIndex(of: current).flatMap { index in
                before[(index + 1)...].first { !gone.contains($0) } ?? before[..<index].last { !gone.contains($0) }
            }
        }
        let index = before.firstIndex { gone.contains($0) }
        let entries = paths.map { library.remove($0) }
        folderItems.removeAll { gone.contains($0) }
        selection.subtract(gone)
        if let browsed, gone.contains(browsed) {
            let after = items
            self.browsed = after.isEmpty ? nil : after[min(index ?? 0, after.count - 1)]
        }
        if let current, gone.contains(current) {
            self.current = nil
            if !isBrowsing, let next { load(next) } else { close() }
        } else {
            settle()
        }
        return entries
    }

    /// After files came back from the Trash.
    func restored(_ paths: [String]) {
        if isBrowsing { browsed = paths.first } else if let first = paths.first { load(first) }
        refreshFolder()
    }

    func openFolderPermissions() { NSWorkspace.shared.open(Permission.settings) }

    func reveal(_ path: String) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }

    /// A short message over the video.
    func say(_ text: String) {
        notice = text
        noticeCount += 1
        let mine = noticeCount
        Task {
            try? await Task.sleep(for: .seconds(3))
            if mine == noticeCount { notice = nil }
        }
    }
}
