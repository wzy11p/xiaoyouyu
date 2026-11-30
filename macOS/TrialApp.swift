import AppKit

@MainActor
final class TrialApp: NSObject, NSApplicationDelegate, NSTableViewDataSource, NSTableViewDelegate {
    private let appName = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? ProcessInfo.processInfo.processName
    let observer = JianyingObserver()
    let window = NSWindow(contentRect:NSRect(x:0,y:0,width:724,height:512),
                          styleMask:[.titled,.resizable,.closable,.miniaturizable],backing:.buffered,defer:false)
    private let choices = BrandPicker()
    private let refresh = BrandActionButton(title:"读取窗口",target:nil,action:nil)
    private let includeScript = BrandToggle(checkboxWithTitle:"同时记录剧本",target:nil,action:nil)
    private let sourceChoices = BrandPicker()
    private let documents = BrandPicker()
    private var documentSource: DocumentSource {
        let index = sourceChoices.indexOfSelectedItem
        return DocumentSource.allCases.indices.contains(index) ? DocumentSource.allCases[index] : .word
    }
    private let calibrate = NSButton(title:"标记标尺与音乐轨",target:nil,action:nil)
    private let start = BrandActionButton(title:"开始记录",target:nil,action:nil)
    private let pause = BrandActionButton(title:"暂停",target:nil,action:nil)
    private let stop = BrandActionButton(title:"结束记录",target:nil,action:nil)
    private let files = BrandActionButton(title:"回看本次记录",target:nil,action:nil)
    private let reference = NSButton(title:"看四步实测",target:nil,action:nil)
    private let permissions = BrandActionButton(title:"打开录屏权限",target:nil,action:nil)
    private let accessibility = BrandActionButton(title:"打开辅助功能设置",target:nil,action:nil)
    private let status = NSTextField(wrappingLabelWithString:"打开剪映工程后，读取要记录的窗口。")
    private let table = NSTableView()
    private let list = NSScrollView()
    private let logPlaceholder = NSTextField(labelWithString:"开始后，这里会按时间列出剪辑操作。")
    private let sessionState = NSTextField(labelWithString:"待机")
    private var deliveryDirectory: URL { Bundle.main.bundleURL.resolvingSymlinksInPath().deletingLastPathComponent() }
    private var targets: [CaptureWindow] = []
    private var scriptWindows: [CaptureWindow] = []
    private var selectedDocument: CaptureWindow?
    private var entries: [LogEntry] = []
    private var journal: SessionJournal?
    private var pendingCount = 0
    private var tracking = false
    private var manuallyPaused = false
    private var busy = false
    private var areas: TimelineAreas?
    private var calibrationWindow: NSWindow?
    private var headsUp: NSPanel?
    private var elapsedTimer: Timer?
    private let elapsed = NSTextField(labelWithString:"00:00")
    private let floatingPause = BrandActionButton(title:"暂停",target:nil,action:nil)
    private let latest = NSTextField(wrappingLabelWithString:"等待所选窗口回到前台。")
    private var liveSource: String?
    private var root: URL { deliveryDirectory.appendingPathComponent("试剪记录",isDirectory:true) }
    private var selected: CaptureWindow? {
        targets.indices.contains(choices.indexOfSelectedItem) ? targets[choices.indexOfSelectedItem] : nil
    }
    private func updateControls() {
        let canConfigure = !tracking && !busy
        choices.isEnabled = canConfigure && !targets.isEmpty
        refresh.isEnabled = canConfigure
        includeScript.isEnabled = canConfigure
        sourceChoices.isEnabled = canConfigure && includeScript.state == .on
        sourceChoices.isHidden = includeScript.state == .off
        documents.isEnabled = canConfigure && includeScript.state == .on && !scriptWindows.isEmpty
        calibrate.isEnabled = canConfigure && selected != nil
        start.isEnabled = canConfigure && pendingCount == 0 && selected != nil &&
            (includeScript.state == .off || selectedDocument != nil)
        pause.isEnabled = tracking
        pause.title = manuallyPaused ? "继续" : "暂停"
        floatingPause.title = pause.title
        stop.isEnabled = tracking
        files.isEnabled = journal != nil && !tracking && pendingCount == 0
        files.isHidden = journal == nil || tracking
        pause.isHidden = !tracking
        stop.isHidden = !tracking
        start.isHidden = tracking
        calibrate.isHidden = selected == nil || tracking
        documents.isHidden = includeScript.state == .off
        refresh.primary = selected == nil
        start.primary = start.isEnabled
        list.isHidden = entries.isEmpty
        logPlaceholder.isHidden = !entries.isEmpty
        if tracking {
            sessionState.stringValue = manuallyPaused || liveSource == "暂停" ? "已暂停" : (liveSource.map { "记录中 · " + $0 } ?? "等待选定窗口")
        } else {
            sessionState.stringValue = journal == nil ? "待机" : "记录已结束"
        }
    }
    private func setStatus(_ text: String) { status.stringValue = text }
    private func row(_ items: [NSView]) -> NSStackView {
        let view = NSStackView()
        view.orientation = .horizontal; view.spacing=8; view.alignment = .centerY
        // Apply the policy before inserting controls that start hidden, so they can reappear.
        view.detachesHiddenViews = false
        items.forEach(view.addArrangedSubview)
        return view
    }

    private func column(_ items: [NSView], spacing: CGFloat) -> NSStackView {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = spacing
        stack.detachesHiddenViews = false
        items.forEach(stack.addArrangedSubview)
        return stack
    }

    private func spacer() -> NSView {
        let space = NSView()
        space.setContentHuggingPriority(.defaultLow, for:.horizontal)
        return space
    }

    private func header() -> NSView {
        let logo = BrandIconView()
        if let url = Bundle.main.url(forResource:"AppIcon",withExtension:"icns") {
            logo.image = NSImage(contentsOf:url)
        }
        logo.imageScaling = .scaleProportionallyUpOrDown
        logo.setAccessibilityElement(false)
        logo.widthAnchor.constraint(equalToConstant:64).isActive = true
        logo.heightAnchor.constraint(equalToConstant:64).isActive = true
        let name = MetallicWordmark(labelWithString:appName)
        name.font = .systemFont(ofSize:27,weight:.semibold)
        name.textColor = BrandStyle.ink
        let purpose = BrandStyle.label("操作记录器",size:13,weight:.regular,color:BrandStyle.secondary)
        let brand = column([name,purpose],spacing:2)
        sessionState.font = .systemFont(ofSize:12,weight:.medium)
        sessionState.textColor = BrandStyle.accent
        let stateGlyph = NSImageView(image:NSImage(systemSymbolName:"circle.inset.filled",accessibilityDescription:nil)!)
        stateGlyph.contentTintColor = BrandStyle.accent
        let state = row([stateGlyph,sessionState])
        state.spacing = 5
        let top = row([logo,brand,spacer(),state])
        top.spacing = 12
        return top
    }

    private func configureButtons() {
        choices.target=self; choices.action = #selector(choiceChanged)
        includeScript.target=self; includeScript.action = #selector(scriptOptionChanged)
        sourceChoices.addItems(withTitles:DocumentSource.allCases.map(\.displayName))
        sourceChoices.setAccessibilityLabel("剧本文档软件")
        sourceChoices.target=self; sourceChoices.action = #selector(scriptOptionChanged)
        if NSWorkspace.shared.urlForApplication(withBundleIdentifier:DocumentSource.word.rawValue) == nil,
           let wps = DocumentSource.allCases.firstIndex(of:.wps) {
            sourceChoices.selectItem(at:wps)
        }
        documents.target=self; documents.action = #selector(documentChanged)
        documents.addItem(withTitle:"未选择文档")
        choices.addItem(withTitle:"尚未选定剪映窗口")
        for menu in [choices,documents] {
            menu.widthAnchor.constraint(lessThanOrEqualToConstant:295).isActive = true
            menu.widthAnchor.constraint(greaterThanOrEqualToConstant:145).isActive = true
            menu.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
            menu.cell?.lineBreakMode = .byTruncatingMiddle
        }
        for (button,action) in [(refresh,#selector(reloadWindows)),(calibrate,#selector(setRegions)),
                                (start,#selector(beginSession)),(stop,#selector(stopSession)),(files,#selector(openFiles)),
                                (pause,#selector(togglePause)),(floatingPause,#selector(togglePause)),
                                (reference,#selector(openExample)),(permissions,#selector(openPermissionSettings)),
                                (accessibility,#selector(openAccessibilitySettings))] {
            button.target=self; button.action=action; button.bezelStyle = .rounded
        }
        for button in [calibrate,reference] {
            button.isBordered = false
            button.contentTintColor = BrandStyle.accent
            button.font = .systemFont(ofSize:12,weight:.medium)
        }
        reference.image = NSImage(systemSymbolName:"play.rectangle",accessibilityDescription:nil)
        reference.imagePosition = .imageLeading
        permissions.isHidden = true
        accessibility.isHidden = true
    }

    private func sourceCard() -> NSView {
        let heading = row([BrandStyle.label("录制来源",size:16,weight:.semibold,color:BrandStyle.ink),spacer(),calibrate])
        let editor = row([BrandStyle.label("剪映工程",size:13,weight:.medium,color:BrandStyle.ink),choices,refresh])
        let script = row([includeScript,sourceChoices,documents])
        let separator = NSBox()
        separator.boxType = .separator
        status.font = .systemFont(ofSize:12)
        status.textColor = BrandStyle.secondary
        status.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        let actions = row([status,permissions,accessibility,spacer(),pause,stop,start])
        let section = column([heading,editor,script,separator,actions],spacing:10)
        for child in [heading,separator,actions] { child.widthAnchor.constraint(equalTo:section.widthAnchor).isActive = true }
        for child in [editor,script] { child.widthAnchor.constraint(lessThanOrEqualTo:section.widthAnchor).isActive = true }
        return BrandStyle.card(around:section,padding:NSEdgeInsets(top:14,left:18,bottom:13,right:18))
    }

    private func journalCard() -> NSView {
        list.documentView = table
        list.hasVerticalScroller = true
        list.autohidesScrollers = true
        list.borderType = .noBorder
        list.drawsBackground = false
        list.wantsLayer = true
        list.layer?.cornerRadius = 12
        list.layer?.cornerCurve = .continuous
        list.layer?.masksToBounds = true
        table.backgroundColor = BrandStyle.surface
        for (identifier,title,width,minimum) in [("time","时间",98,78),("source","来源",68,54),("statement","操作说明",416,180)] {
            let field = NSTableColumn(identifier:NSUserInterfaceItemIdentifier(identifier))
            field.title = title; field.width = CGFloat(width); field.minWidth = CGFloat(minimum)
            table.addTableColumn(field)
        }
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.dataSource=self; table.delegate=self
        table.target=self; table.doubleAction = #selector(openEntry)
        table.rowHeight=40; table.usesAlternatingRowBackgroundColors=false
        let header = row([BrandStyle.label("操作记录",size:16,weight:.semibold,color:BrandStyle.ink),spacer(),files,reference])
        let body = NSView()
        logPlaceholder.font = .systemFont(ofSize:13)
        logPlaceholder.textColor = BrandStyle.secondary
        for item in [list,logPlaceholder] {
            item.translatesAutoresizingMaskIntoConstraints=false
            body.addSubview(item)
        }
        NSLayoutConstraint.activate([
            list.topAnchor.constraint(equalTo:body.topAnchor),list.bottomAnchor.constraint(equalTo:body.bottomAnchor),
            list.leadingAnchor.constraint(equalTo:body.leadingAnchor),list.trailingAnchor.constraint(equalTo:body.trailingAnchor),
            logPlaceholder.centerXAnchor.constraint(equalTo:body.centerXAnchor),logPlaceholder.centerYAnchor.constraint(equalTo:body.centerYAnchor)
        ])
        let divider = NSBox()
        divider.boxType = .separator
        let section = column([header,divider,body],spacing:8)
        for child in [header,divider,body] { child.widthAnchor.constraint(equalTo:section.widthAnchor).isActive = true }
        body.heightAnchor.constraint(greaterThanOrEqualToConstant:35).isActive = true
        return BrandStyle.card(around:section,padding:NSEdgeInsets(top:13,left:18,bottom:12,right:18))
    }

    func applicationDidFinishLaunching(_ note: Notification) {
        let menu = NSMenu()
        let item = NSMenuItem()
        menu.addItem(item)
        let appMenu = NSMenu()
        appMenu.addItem(withTitle:"退出" + appName,action:#selector(NSApplication.terminate(_:)),keyEquivalent:"q")
        item.submenu = appMenu; NSApp.mainMenu = menu
        NSApp.appearance = BrandStyle.appearance
        window.appearance = BrandStyle.appearance
        window.title = appName
        window.titlebarAppearsTransparent = true
        window.backgroundColor = BrandStyle.canvas
        window.setFrameAutosaveName("PangGuanYuRecorder")
        window.minSize = NSSize(width:624,height:466)
        window.isReleasedWhenClosed = false
        configureButtons()
        let top = header(), sources = sourceCard(), journal = journalCard()
        let layout = column([top,sources,journal],spacing:13)
        let content = window.contentView!
        content.addSubview(layout)
        layout.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            layout.leadingAnchor.constraint(equalTo:content.leadingAnchor,constant:22),
            layout.trailingAnchor.constraint(equalTo:content.trailingAnchor,constant:-22),
            layout.topAnchor.constraint(equalTo:content.topAnchor,constant:8),
            layout.bottomAnchor.constraint(equalTo:content.bottomAnchor,constant:-20)
        ])
        for child in [top,sources,journal] { child.widthAnchor.constraint(equalTo:layout.widthAnchor).isActive = true }
        updateControls()
        window.center(); window.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps:true)
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationWillTerminate(_ note: Notification) { observer.stop(); hideHeadsUp(); journal?.finishWrites() }

    @objc func reloadWindows() {
        guard !busy && !tracking else { return }
        busy=true; updateControls()
        let previous = selected
        Task { @MainActor in
            defer { busy=false; updateControls() }
            do {
                let list = try await observer.windows()
                permissions.isHidden=true
                choices.removeAllItems(); targets=list; areas=nil
                for target in list {
                    choices.addItem(withTitle:"\(target.title.isEmpty ? "剪映窗口" : target.title)  ·  \(target.id)")
                }
                if let index = list.firstIndex(where: { $0.id == previous?.id && $0.pid == previous?.pid }) {
                    choices.selectItem(at:index)
                }
                choiceChanged()
                if includeScript.state == .on { await loadDocuments() }
                if list.isEmpty { choices.addItem(withTitle:"尚未选定剪映窗口"); setStatus("没有找到可见的剪映窗口。请打开测试草稿，再点「读取窗口」。") }
            } catch {
                choices.removeAllItems(); choices.addItem(withTitle:"尚未选定剪映窗口"); targets=[]; areas=nil; clearDocuments()
                showWindowError(error)
            }
        }
    }

    private func clearDocuments() {
        selectedDocument=nil; accessibility.isHidden=true
        documents.removeAllItems()
        documents.addItem(withTitle:includeScript.state == .on ? "请选择一份剧本…" : "未选择文档")
        scriptWindows = []
    }

    private func loadDocuments() async {
        clearDocuments()
        do {
            scriptWindows = try await observer.documentWindows(documentSource)
            for document in scriptWindows {
                documents.addItem(withTitle:"\(document.title)  ·  \(document.id)")
            }
            documentChanged()
        } catch { showWindowError(error, needsAccessibility: !AXIsProcessTrusted()) }
    }

    @objc func scriptOptionChanged() {
        guard !busy && !tracking else { return }
        guard includeScript.state == .on else {
            clearDocuments(); choiceChanged(); updateControls(); return
        }
        if targets.isEmpty { reloadWindows(); return }
        busy=true; updateControls()
        Task { @MainActor in
            defer { busy=false; updateControls() }
            await loadDocuments()
        }
    }

    @objc func documentChanged() {
        selectedDocument=nil
        let index=documents.indexOfSelectedItem - 1
        if scriptWindows.indices.contains(index) {
            do {
                selectedDocument=try observer.bindDocument(scriptWindows[index], source:documentSource)
                setStatus("已选定剧本。记录时只保留这份\(documentSource.displayName)文档的可见画面。")
            } catch {
                documents.selectItem(at:0); showWindowError(error, needsAccessibility: !AXIsProcessTrusted())
            }
        } else if scriptWindows.isEmpty {
            setStatus("没有找到可选的\(documentSource.displayName)剧本。打开本地文档后点「读取窗口」，也可以取消勾选只记录剪映。")
        } else {
            setStatus("请在文档列表里选定本次使用的剧本。")
        }
        updateControls()
    }
    func showWindowError(_ error: Error, needsAccessibility: Bool = false) {
        let screenDenied = (error as? ObservationError)?.requiresScreenRecordingPermission == true
        permissions.isHidden = !screenDenied
        accessibility.isHidden = screenDenied || !needsAccessibility
        setStatus(error.localizedDescription)
    }

    private func calibrationKey(_ win: CaptureWindow) -> String {
        "areas.\(win.id).\(Int(win.bounds.width))x\(Int(win.bounds.height))"
    }
    @objc func choiceChanged() {
        guard let target=selected else {
            setStatus("打开剪映测试草稿后，点「读取窗口」选择工程。")
            return
        }
        areas=UserDefaults.standard.data(forKey:calibrationKey(target)).flatMap { try? JSONDecoder().decode(TimelineAreas.self,from:$0) }
        setStatus(areas == nil ? "首次试剪请标记时间标尺和音乐行。直接开始会记录基础操作。" : "已载入这个窗口的区域标记。剪映布局有变化时请重新标记。")
        updateControls()
    }
    @objc func setRegions() {
        guard let target=selected, !busy && !tracking else { return }
        busy=true; updateControls()
        Task { @MainActor [self] in
            do {
                let preview=try await observer.preview(target)
                let box = NSWindow(contentRect:NSRect(x:0,y:0,width:850,height:570), styleMask:[.titled,.resizable], backing:.buffered,defer:false)
                box.title="标记剪映时间线"; box.isReleasedWhenClosed=false
                box.backgroundColor=BrandStyle.canvas; box.titlebarAppearsTransparent=true
                let text=NSTextField(wrappingLabelWithString:"第一步　横向框选带时间刻度的标尺，只框标尺这一行。")
                let canvas=CalibrationCanvas(image:preview)
                let cancel=BrandActionButton(title:"取消",target:self,action:#selector(closeCalibration))
                let stack=NSStackView(views:[text,canvas,cancel]); stack.orientation = .vertical; stack.alignment = .leading
                let content=box.contentView!; content.addSubview(stack); stack.translatesAutoresizingMaskIntoConstraints=false
                NSLayoutConstraint.activate([
                    stack.leadingAnchor.constraint(equalTo:content.leadingAnchor,constant:12),
                    stack.trailingAnchor.constraint(equalTo:content.trailingAnchor,constant:-12),
                    stack.topAnchor.constraint(equalTo:content.topAnchor,constant:10),
                    stack.bottomAnchor.constraint(equalTo:content.bottomAnchor,constant:-10),
                    canvas.widthAnchor.constraint(equalTo:stack.widthAnchor),canvas.heightAnchor.constraint(greaterThanOrEqualToConstant:180)
                ])
                canvas.instruction = { text.stringValue=$0 }
                canvas.completed = { [weak self] result in
                    guard let self else { return }
                    self.areas=result
                    if let data=try? JSONEncoder().encode(result) { UserDefaults.standard.set(data,forKey:self.calibrationKey(target)) }
                    self.setStatus("已标记两个区域。点「开始记录」，然后回剪映剪片。")
                    self.closeCalibration()
                }
                calibrationWindow=box
                window.beginSheet(box, completionHandler: nil)
            } catch {
                busy=false; updateControls(); setStatus("取预览失败。\(error.localizedDescription)")
            }
        }
    }
    @objc func closeCalibration() {
        if let box=calibrationWindow { window.endSheet(box); box.orderOut(nil) }
        calibrationWindow=nil; busy=false; updateControls()
    }
    @objc func beginSession() {
        guard let win=selected, !tracking && !busy && pendingCount == 0,
              includeScript.state == .off || selectedDocument != nil else { return }
        do {
            try observer.start(win,word:selectedDocument,
                onGesture:{ [weak self] event in self?.receive(event) },
                onActivity:{ [weak self] activity in self?.receiveActivity(activity) },
                onStatus:{ [weak self] text in self?.observerStatus(text) })
            journal=try SessionJournal(root:root)
            entries=[]; table.reloadData()
            tracking=true; manuallyPaused=false; liveSource=nil; updateControls()
            showHeadsUp()
            if let app=NSRunningApplication(processIdentifier:win.pid) {
                app.activate(options:[])
            }
        } catch {
            observer.stop(); tracking=false; updateControls(); setStatus("未能开始。\(error.localizedDescription)")
        }
    }
    private func observerStatus(_ text: String) {
        if text.hasPrefix("已停止") {
            tracking=false; manuallyPaused=false
            hideHeadsUp(); updateControls()
        } else {
            headsUp?.title=appName + " · " + text
        }
        setStatus(text)
    }

    @objc func togglePause() {
        guard tracking else { return }
        manuallyPaused.toggle()
        observer.setPaused(manuallyPaused); updateControls()
    }
    private func showHeadsUp() {
        if headsUp == nil {
            let pane=NSPanel(contentRect:NSRect(x:0,y:0,width:320,height:106),
                styleMask:[.titled,.utilityWindow,.nonactivatingPanel],backing:.buffered,defer:false)
            pane.appearance = BrandStyle.appearance
            pane.backgroundColor = BrandStyle.surface
            pane.titlebarAppearsTransparent = true
            pane.hidesOnDeactivate=false; pane.isFloatingPanel=true; pane.level = .floating
            pane.collectionBehavior=[.moveToActiveSpace,.fullScreenAuxiliary]
            let end=BrandActionButton(title:"结束并回看",target:self,action:#selector(finishFromPanel))
            elapsed.font = .monospacedDigitSystemFont(ofSize:12, weight:.medium)
            elapsed.toolTip = "本次记录时长，包含暂停时间"
            elapsed.textColor = BrandStyle.secondary
            latest.textColor = BrandStyle.ink
            latest.font = .systemFont(ofSize:13,weight:.medium)
            latest.maximumNumberOfLines = 2
            latest.lineBreakMode = .byTruncatingTail
            let controls = row([elapsed,spacer(),floatingPause,end])
            let paneStack=NSStackView(views:[latest,controls]); paneStack.orientation = .vertical
            paneStack.alignment = .leading; paneStack.spacing=8
            let body=pane.contentView!; body.addSubview(paneStack); paneStack.translatesAutoresizingMaskIntoConstraints=false
            NSLayoutConstraint.activate([paneStack.leadingAnchor.constraint(equalTo:body.leadingAnchor,constant:14),
                paneStack.trailingAnchor.constraint(equalTo:body.trailingAnchor,constant:-14),
                paneStack.centerYAnchor.constraint(equalTo:body.centerYAnchor),
                latest.widthAnchor.constraint(equalTo:paneStack.widthAnchor),
                controls.widthAnchor.constraint(equalTo:paneStack.widthAnchor)])
            if let screen=window.screen ?? NSScreen.main {
                pane.setFrameTopLeftPoint(NSPoint(x:screen.visibleFrame.maxX-324,y:screen.visibleFrame.maxY-10))
            }
            headsUp=pane
        }
        headsUp?.title=appName + " · 等待所选窗口"
        latest.stringValue="切回选定的窗口后开始采集。"
        elapsed.stringValue="00:00"
        let startTime = ProcessInfo.processInfo.systemUptime
        let timer = Timer(timeInterval:1, repeats:true) { [weak self] _ in
            MainActor.assumeIsolated {
                let seconds = Int(ProcessInfo.processInfo.systemUptime - startTime)
                self?.elapsed.stringValue = String(format:"%02d:%02d", seconds / 60, seconds % 60)
            }
        }
        elapsedTimer=timer; RunLoop.main.add(timer,forMode:.common)
        headsUp?.orderFrontRegardless()
    }
    private func hideHeadsUp() {
        elapsedTimer?.invalidate(); elapsedTimer=nil
        headsUp?.orderOut(nil)
    }
    @objc func finishFromPanel() {
        stopSession(); NSApp.activate(ignoringOtherApps:true); window.makeKeyAndOrderFront(nil)
    }
    private func receiveActivity(_ activity: ObservationActivity) {
        guard beginWrite(), let journal else { return }
        switch activity {
        case .jianying:
            liveSource="剪映"; latest.stringValue="已进入本次选定的剪映工程。"
        case .word:
            liveSource="Word"; latest.stringValue="已取得所选剧本的可见画面。"
        case .wps:
            liveSource=DocumentSource.wps.displayName; latest.stringValue="已取得所选剧本的可见画面。"
        case .gap(_, let manual):
            liveSource="暂停"
            latest.stringValue=manual ? "点「继续」后恢复本次记录。" : "切回已选窗口后自动继续。"
        }
        updateControls()
        journal.recordActivity(activity) { [weak self] result in self?.didWrite(result) }
    }
    private func receive(_ event: ObservedGesture) {
        guard beginWrite(), let journal else { return }
        journal.record(event,areas:areas) { [weak self] result in self?.didWrite(result) }
    }
    private func beginWrite() -> Bool {
        guard tracking, journal != nil else { return false }
        guard pendingCount < 12 else {
            stopSession(); setStatus("记录积压，已停止采集。已收到的记录正在保存，本次末尾有缺口。"); return false
        }
        pendingCount += 1
        return true
    }
    private func didWrite(_ result: Result<LogEntry,Error>) {
        pendingCount -= 1
        switch result {
        case .success(let entry):
            entries.append(entry)
            updateControls()
            if tracking && liveSource == entry.source { latest.stringValue=entry.statement }
            table.reloadData(); table.scrollRowToVisible(entries.count-1)
            if !tracking && pendingCount == 0 && status.stringValue.hasPrefix("正在保存") {
                setStatus("已停止 · 本次留下 \(entries.count) 条记录。")
            }
        case .failure(let error):
            stopSession(); setStatus("记录写入失败，已停止。\(error.localizedDescription)")
        }
    }
    @objc func stopSession() {
        observer.stop(); tracking=false; manuallyPaused=false; hideHeadsUp(); updateControls()
        setStatus(pendingCount > 0 ? "正在保存最后 \(pendingCount) 条记录…" : "已停止 · 本次留下 \(entries.count) 条记录。双击一条可查看详情。")
    }
    @objc func openFiles() { if let journal { NSWorkspace.shared.open(journal.indexURL) } }
    @objc func openExample() {
        let file=deliveryDirectory.appendingPathComponent("剪映四步实机回看.html")
        if FileManager.default.fileExists(atPath:file.path) { NSWorkspace.shared.open(file) }
        else { setStatus("请将本工具和「剪映四步实机回看.html」保存在同一目录。") }
    }
    @objc func openPermissionSettings() {
        if let url=URL(string:"x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }
    @objc func openAccessibilitySettings() {
        if let url=URL(string:"x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }
    @objc func openEntry() {
        let i=table.clickedRow
        if entries.indices.contains(i) { NSWorkspace.shared.open(entries[i].page) }
    }
    func numberOfRows(in tableView: NSTableView) -> Int { entries.count }
    func tableView(_ tableView:NSTableView,viewFor tableColumn:NSTableColumn?, row:Int)->NSView? {
        let entry=entries[row]
        let value: String
        switch tableColumn?.identifier.rawValue {
        case "time": value=entry.time
        case "source": value=entry.source
        default: value=entry.statement
        }
        let text=NSTextField(wrappingLabelWithString:value)
        text.toolTip=value
        text.font = tableColumn?.identifier.rawValue == "time" ? .monospacedDigitSystemFont(ofSize:12,weight:.regular) : .systemFont(ofSize:12)
        text.textColor = BrandStyle.ink
        return text
    }
}
