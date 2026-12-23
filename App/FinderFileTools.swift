import AppKit

extension Toolkit {
    var favoriteFinderDestinations: [String] {
        FinderMenuPreferences.normalizedPaths(UserDefaults.standard.stringArray(forKey: "Finder.favoriteDestinations") ?? [])
    }

    func addFinderFolder(watched: Bool) {
        let title = watched ? "添加到右键扩展" : "添加常用目标"
        guard let selected = chooseFolder(prompt: "添加", message: title, canCreate: false) else { return }
        let path = selected.resolvingSymlinksInPath().standardizedFileURL.path
        guard path != "/" else {
            showMessage("请选择更具体的文件夹", "可以选择外接卷本身或其中的文件夹。")
            return
        }
        if watched {
            var preferences = finderMenuPreferences
            preferences.watchedFolderPaths = FinderMenuPreferences.normalizedPaths(preferences.watchedFolderPaths + [path])
            if preferences != finderMenuPreferences { saveFinderMenuPreferences(preferences) }
        } else {
            UserDefaults.standard.set(FinderMenuPreferences.normalizedPaths(favoriteFinderDestinations + [path]),
                                      forKey: "Finder.favoriteDestinations")
        }
    }

    func removeFinderFolder(_ path: String, watched: Bool) {
        if watched {
            var preferences = finderMenuPreferences
            preferences.watchedFolderPaths.removeAll { $0 == path }
            saveFinderMenuPreferences(preferences)
        } else {
            UserDefaults.standard.set(favoriteFinderDestinations.filter { $0 != path }, forKey: "Finder.favoriteDestinations")
        }
    }

    private func chooseTransferFolder(title: String, count: Int) -> URL? {
        let favorites = favoriteFinderDestinations.compactMap { path -> URL? in
            var directory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: path, isDirectory: &directory), directory.boolValue else { return nil }
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        let detail = "选择 \(title) \(count) 个项目的目标文件夹。"
        if !favorites.isEmpty {
            let choices = favorites.map(\.path) + ["选择其他文件夹…"]
            guard let index = chooseOption(title + "到文件夹", detail: detail, options: choices, confirmTitle: title) else { return nil }
            if index < favorites.count { return favorites[index] }
        }
        return chooseFolder(prompt: title, message: detail)
    }

    func createFromTemplate(near source: URL) {
        do {
            let folder = try FileActions.containingFolder(for: source)
            let builtIns = FileActions.Template.allCases
            guard let index = chooseOption("用模板新建文件", detail: folder.path,
                                           options: builtIns.map(\.title) + ["从文件选择模板…"]) else { return }
            let template: URL?
            let preset: FileActions.Template?
            if index < builtIns.count {
                preset = builtIns[index]
                template = nil
            } else {
                let open = NSOpenPanel()
                open.prompt = "使用模板"
                open.canChooseDirectories = false
                open.resolvesAliases = true
                guard open.runModal() == .OK, let selected = open.url else { return }
                guard try selected.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
                    showMessage("无法使用此模板", "请选择普通文件。")
                    return
                }
                template = selected
                preset = nil
            }
            let panel = NSSavePanel()
            panel.directoryURL = folder
            panel.canCreateDirectories = true
            let ext = preset == .markdown ? "md" : preset?.rawValue ?? template?.pathExtension ?? ""
            panel.nameFieldStringValue = ext.isEmpty ? "新建文件" : "新建文件." + ext
            panel.prompt = "新建"
            guard panel.runModal() == .OK, let file = panel.url else { return }
            try FileActions.validateName(file.lastPathComponent)
            if let template {
                runFileOperations([.init(source: template, destination: file)], operation: .copy, title: "从模板新建")
                return
            }
            if let preset { try preset.contents.write(to: file, options: .withoutOverwriting) }
            NSWorkspace.shared.activateFileViewerSelecting([file])
        } catch {
            showMessage("无法新建模板文件", error.localizedDescription)
        }
    }

    func transferFiles(_ files: [URL], move: Bool) {
        guard !isPerformingFinderBatch else { return }
        let title = move ? "移动" : "复制"
        guard let folder = chooseTransferFolder(title: title, count: files.count) else { return }
        let plan = files.map {
            FileActions.Transfer(source: $0, destination: folder.appendingPathComponent($0.lastPathComponent))
        }
        runFileOperations(plan, operation: move ? .move : .copy, title: title)
    }

    func convertImages(_ files: [URL]) {
        guard !isPerformingFinderBatch else { return }
        let formats = FileActions.ImageFormat.allCases
        guard let formatIndex = chooseOption("转换图片格式", detail: "所选图片将另存为新文件。对于多帧图片，只转换第一帧。",
                                                  options: formats.map { $0.rawValue.uppercased() }) else { return }
        let format = formats[formatIndex]
        guard let folder = chooseFolder(prompt: "转换", message: "选择转换后图片的保存位置。") else { return }
        let plan = files.map { source in
            let stem = source.deletingPathExtension().lastPathComponent
            let suffix = source.pathExtension.lowercased() == format.fileExtension ? "（转换）" : ""
            return FileActions.Transfer(
                source: source, destination: folder.appendingPathComponent(stem + suffix)
                    .appendingPathExtension(format.fileExtension)
            )
        }
        runFileOperations(plan, operation: .convert(format), title: "转换图片")
    }

    func renameFiles(_ files: [URL]) {
        guard !isPerformingFinderBatch else { return }
        let prefix = NSTextField()
        let suffix = NSTextField()
        prefix.placeholderString = "前缀"
        suffix.placeholderString = "后缀"
        prefix.setAccessibilityLabel("文件名前缀")
        suffix.setAccessibilityLabel("文件名后缀")
        let fields = NSStackView(views: [prefix, suffix])
        fields.orientation = .vertical
        fields.alignment = .leading
        prefix.widthAnchor.constraint(equalTo: fields.widthAnchor).isActive = true
        suffix.widthAnchor.constraint(equalTo: fields.widthAnchor).isActive = true
        fields.frame = NSRect(x: 0, y: 0, width: 340, height: 54)

        let input = NSAlert()
        input.messageText = "批量改名"
        input.informativeText = "可在文件名开头或扩展名前添加文字。文件扩展名会保留。"
        input.accessoryView = fields
        input.addButton(withTitle: "预览")
        input.addButton(withTitle: "取消")
        input.window.initialFirstResponder = prefix
        NSApp.activate(ignoringOtherApps: true)
        guard input.runModal() == .alertFirstButtonReturn else { return }

        do {
            let plan = try FileActions.renamePlan(for: files, prefix: prefix.stringValue, suffix: suffix.stringValue)
            let review = NSAlert()
            review.messageText = "确认改名 \(plan.count) 个项目"
            review.informativeText = "同名目标会保留，并在结果中列出。"
            review.accessoryView = finderDetails(plan.map {
                "\($0.source.lastPathComponent) → \($0.destination.lastPathComponent)"
            }.joined(separator: "\n"))
            review.addButton(withTitle: "改名")
            review.addButton(withTitle: "取消")
            guard review.runModal() == .alertFirstButtonReturn else { return }
            runFileOperations(plan, operation: .rename, title: "改名")
        } catch {
            showMessage("无法生成改名方案", error.localizedDescription)
        }
    }

    func groupFilesByName(_ files: [URL]) {
        guard !isPerformingFinderBatch else { return }
        do {
            let groups = try FileActions.groupByFileName(files)
            let plan = groups.flatMap(\.transfers)
            let alert = NSAlert()
            alert.messageText = "按文件名整理 \(plan.count) 个文件"
            alert.informativeText = "同一目录下，同名但扩展名不同的文件归入同一个新文件夹。已有的同名项目会保留。"
            alert.accessoryView = finderDetails(plan.map { $0.source.path + " → " + $0.destination.path }.joined(separator: "\n"))
            alert.addButton(withTitle: "新建并移动")
            alert.addButton(withTitle: "取消")
            NSApp.activate(ignoringOtherApps: true)
            guard alert.runModal() == .alertFirstButtonReturn else { return }
            runFinderBatch(count: plan.count, title: "整理") { groups.flatMap(FileActions.moveIntoNamedFolder) }
        } catch {
            showMessage("无法按文件名整理", error.localizedDescription)
        }
    }

    private func runFileOperations(_ plan: [FileActions.Transfer], operation: FileActions.Operation, title: String) {
        runFinderBatch(count: plan.count, title: title) {
            try FileActions.validatePlan(plan, for: operation)
            return plan.compactMap { item -> String? in
                do {
                    try FileActions.perform(operation, on: item)
                    return nil
                } catch {
                    return "\(item.source.path)\n\(error.localizedDescription)"
                }
            }
        }
    }

    private func runFinderBatch(count: Int, title: String, perform: @escaping () throws -> [String]) {
        guard !isPerformingFinderBatch else { return }
        isPerformingFinderBatch = true
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result(catching: perform)
            DispatchQueue.main.async {
                self.isPerformingFinderBatch = false
                switch result {
                case .success(let failures):
                    let alert = NSAlert()
                    alert.messageText = "\(title)完成 \(count - failures.count) / \(count) 项"
                    if !failures.isEmpty {
                        alert.alertStyle = .warning
                        alert.informativeText = "以下项目未完成。"
                        alert.accessoryView = self.finderDetails(failures.joined(separator: "\n\n"))
                    }
                    NSApp.activate(ignoringOtherApps: true)
                    alert.runModal()
                case .failure(let error):
                    self.showMessage("无法\(title)", error.localizedDescription)
                }
            }
        }
    }

    private func chooseOption(_ title: String, detail: String, options: [String], confirmTitle: String = "继续") -> Int? {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        let choices = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 340, height: 26))
        choices.addItems(withTitles: options)
        alert.accessoryView = choices
        alert.addButton(withTitle: confirmTitle)
        alert.addButton(withTitle: "取消")
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal() == .alertFirstButtonReturn ? choices.indexOfSelectedItem : nil
    }

    private func chooseFolder(prompt: String, message: String, canCreate: Bool = true) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = canCreate
        panel.prompt = prompt
        panel.message = message
        NSApp.activate(ignoringOtherApps: true)
        return panel.runModal() == .OK ? panel.url : nil
    }

    private func finderDetails(_ contents: String) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.frame = NSRect(x: 0, y: 0, width: 500, height: 245)
        if let text = scroll.documentView as? NSTextView {
            text.isEditable = false
            text.string = contents
        }
        return scroll
    }
}
