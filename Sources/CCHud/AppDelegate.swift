import AppKit
import SwiftUI
import CCHudCore

@MainActor
final class WeakPanelRef {
    weak var panel: HUDPanel?
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// 额度存档跨重启保活（同窗口内用量只增不减，重启不该把高水位丢掉）
    let store = StateStore(defaults: .standard)
    /// 全屏动画闸门：同一时间只放行一个全屏动画，其余排队。完成动画、通知动画共用这唯一一个。
    let fullscreenGate = FullscreenGate()
    /// lazy：属性初始化式里引用不了 fullscreenGate，等 self 就绪后第一次用到时再建
    lazy var animator = CompletionAnimator(gate: fullscreenGate)
    /// 通用通知（cc-hud-emit notice）的全屏动画，和完成动画共用闸门、排队播放
    lazy var noticeAnimator = NoticeAnimator(gate: fullscreenGate)
    let questionPrompt = QuestionPromptController()
    let burnoutAlert = BurnoutAlertController()
    var server: EventServer?
    var panel: HUDPanel?
    var statusItem: StatusItemController?
    var updateController: UpdateController?
    var livenessTimer: Timer?
    /// 多显示器窗口位置恢复（事件驱动，无定时器）
    let layoutKeeper = LayoutKeeper()
    /// 菜单栏标题的分钟心跳。锚点与额度卡片的 TimelineView 一致（QuotaClock.minuteAnchor），
    /// 保证两处显示不会错开一分钟。
    private var stripTimer: Timer?
    var scanTask: Task<Void, Never>?
    private var previewTask: Task<Void, Never>?
    private let hoverState = HoverState()
    private var hoverMonitors: [Any] = []

    private var claudeDir: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude")
    }
    private var installer: Installer {
        // emit 二进制：app bundle Resources，开发时退回构建目录
        let candidates = [
            Bundle.main.resourceURL?.appendingPathComponent("cc-hud-emit"),
            Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("cc-hud-emit"),
        ].compactMap { $0 }
        let src = candidates.first { FileManager.default.fileExists(atPath: $0.path) } ?? candidates[0]
        return Installer(claudeDir: claudeDir, emitSourceURL: src)
    }

    /// 悬停判定：用「鼠标位置 vs 窗口 frame」而非随内容缩放的 tracking area，根除展开/收起抖动环。
    /// 鼠标移动时复核；frame 命中即悬停。窗口缩放本身不产生鼠标事件 → 不会误翻悬停态。
    /// 全局监视器覆盖 app 非 active（终端聚焦）时；本地监视器覆盖 app active 时。
    private func installHoverMonitor(panelRef: WeakPanelRef) {
        // 只听 .mouseMoved：拖动时是 .leftMouseDragged，不应触发悬停展开（会和拖动打架）。
        let mask: NSEvent.EventTypeMask = [.mouseMoved]
        let global = NSEvent.addGlobalMonitorForEvents(matching: mask) { _ in
            MainActor.assumeIsolated {
                panelRef.panel?.updateHover(at: NSEvent.mouseLocation)
            }
        }
        let local = NSEvent.addLocalMonitorForEvents(matching: mask) { event in
            MainActor.assumeIsolated {
                panelRef.panel?.updateHover(at: NSEvent.mouseLocation)
            }
            return event
        }
        if let global { hoverMonitors.append(global) }
        if let local { hoverMonitors.append(local) }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        // 0. 覆盖安装后双击新版本：让旧实例退出（socket 由本实例接管）。
        // 等旧实例真正退完再继续——否则它退出时的清理会与本实例的 bind 竞态。
        if let bid = Bundle.main.bundleIdentifier, !bid.isEmpty {
            let myPid = ProcessInfo.processInfo.processIdentifier
            let others = NSRunningApplication.runningApplications(withBundleIdentifier: bid)
                .filter { $0.processIdentifier != myPid }
            for other in others { other.terminate() }
            let deadline = Date().addingTimeInterval(2)
            while Date() < deadline, others.contains(where: { !$0.isTerminated }) {
                usleep(50_000)
            }
            for other in others where !other.isTerminated { other.forceTerminate() }
        }

        // 1. 安装接入（尊重用户的卸载意愿：卸载过则不自动重装）。
        // 开发构建(swift run/裸二进制,非生产 bundle id)一律跳过——runInstall 会覆盖
        // 生产 emit、EventServer 会抢生产 socket,把用户正在用的 HUD 变聋(2026-07-03 事故)。
        if !Self.isDevBuild {
            runInstall(force: false)
        }

        // 2. 事件服务 + 完成动画 / 提问提示触发（均带焦点静默：正看着的终端 tab 不弹）
        store.onCompletion = { [weak self] session, elapsed in
            let item = CompletionItem(
                name: session.projectName,
                time: Format.clock(elapsed),
                task: SessionTitleResolver.title(for: session) ?? "")
            self?.triggerUnlessFocused(session, kind: "完成") { $0.animator.trigger(item) }
        }
        store.onCompactDone = { [weak self] session, elapsed in
            let item = CompletionItem(
                name: session.projectName,
                time: Format.clock(elapsed),
                task: SessionTitleResolver.title(for: session) ?? "",
                verb: "上下文已压缩")
            self?.triggerUnlessFocused(session, kind: "压缩完成") { $0.animator.trigger(item) }
        }
        store.onQuestion = { [weak self] session, questions in
            let item = QuestionPromptItem(sid: session.id,
                                          project: session.projectName,
                                          questions: questions)
            self?.triggerUnlessFocused(session, kind: "提问") { $0.questionPrompt.present(item) }
        }
        store.onQuestionResolved = { [weak self] sid in
            self?.questionPrompt.resolve(sid: sid)
        }
        // 额度燃尽预警：5h 按当前速率会提前烧光时弹全屏卡（升档才弹、不静默——账户级提醒）
        store.onBurnoutWarning = { [weak self] remainingPct, dropMinutes, timeLeft in
            guard BurnoutAlertController.enabled else { return }
            self?.burnoutAlert.present(remainingPct: remainingPct, dropMinutes: dropMinutes, timeLeft: timeLeft)
        }
        questionPrompt.onJump = { [weak self] sid in
            guard let s = self?.store.sessions[sid] else { return }
            JumpService.jump(to: s)
        }
        // 动画出现在用户焦点屏（前台窗口所在屏），不是 HUD 挂着的屏——
        // HUD 常驻副屏 1、人在副屏 2 干活时，提示要追人不追面板
        animator.screenProvider = { FocusedScreen.current() }
        noticeAnimator.screenProvider = { FocusedScreen.current() }
        burnoutAlert.screenProvider = { FocusedScreen.current() }
        let server = EventServer(
            socketPath: Self.isDevBuild ? installer.devSocketPath : installer.socketPath,
            onEnvelope: { [weak self] env in
            Task { @MainActor in
                // 通用通知：只播动画，不进会话状态机（store.apply 一进去就会刷新「最近收到事件」）。
                // 载荷不合格时兜底解码交出的信封 notice 是 nil：同样在这里拦下，什么都不播。
                if env.kind == "notice" {
                    if let notice = env.notice { self?.noticeAnimator.trigger(notice) }
                    return
                }
                // 诊断探针：用信封里的真实身份跑一遍焦点判定，只写日志、不进会话列表
                if env.payload.hookEventName == "CCHudFocusProbe" {
                    self?.runFocusProbe(env)
                    return
                }
                self?.store.apply(env)
            }
        }, onDecodeFailure: { [weak self] in
            Task { @MainActor in self?.store.noteDecodeFailure() }
        })
        var serverError: String? = nil
        do { try server.start() } catch { serverError = "事件服务启动失败：\(error.localizedDescription)" }
        self.server = server

        // 3. HUD 面板（尺寸由 SwiftUI 内容驱动，经弱引用回灌面板）
        let panelRef = WeakPanelRef()
        let root = HUDRootView(store: store,
                               onRowTap: { session in JumpService.jump(to: session) },
                               onSizeChange: { size in panelRef.panel?.applyContentSize(size) },
                               onVisibleHeightChange: { h in panelRef.panel?.setVisibleHeight(h) },
                               onShapeChange: { kind in panelRef.panel?.setShape(kind) },
                               hover: hoverState)
        let panel = HUDPanel(rootView: root)
        panel.hoverState = hoverState
        panelRef.panel = panel
        self.panel = panel
        // 会话浮窗按存档恢复显隐。默认仍是隐藏（key 未设 = false）——菜单栏那行额度已经够看，
        // 浮窗是"要看会话列表时才叫出来"的东西，不该一装上就占屏；但用户那一次点击要记住：
        // 进程重启不全是用户发起的（「登录时启动」自己拉起、自动更新 scheduleRelaunch 自己重启），
        // 不记就等于替用户把窗关了，而这个 app 是 LSUIElement，叫回来的唯一入口是菜单栏那一格。
        panel.restoreVisibility()

        installHoverMonitor(panelRef: panelRef)

        // 4. 菜单栏(更新控制器先建——菜单要渲染更新状态)
        let updateController = UpdateController()
        self.updateController = updateController
        statusItem = StatusItemController(
            updateController: updateController,
            togglePanel: { [weak self] in self?.panel?.toggleVisible() },
            reinstall: { [weak self] in self?.runInstall(force: true) },
            uninstall: { [weak self] in
                guard let self else { return }
                try? self.installer.uninstall()
                UserDefaults.standard.set(true, forKey: Self.uninstalledKey)
                self.statusItem?.setInstallState(.uninstalled)
            },
            eventStatus: { [weak self] in
                guard let self else { return "" }
                let fails = self.store.decodeFailures
                let failNote = fails > 0 ? "（解析失败 \(fails)）" : ""
                guard let last = self.store.lastEventReceivedAt else {
                    return "最近收到事件：尚未收到\(failNote)"
                }
                let s = Int(Date().timeIntervalSince(last))
                let age = s < 60 ? "\(s) 秒前" : (s < 3600 ? "\(s / 60) 分钟前" : "\(s / 3600) 小时前")
                return "最近收到事件：\(age)\(failNote)"
            },
            previewAnimation: { [weak self] _ in
                // 成对预览：先播完成动画，播完接提问卡片（同一方案族）。
                // 重置式：每次切换先清掉上一次预览（取消挂起的提问任务 + 中断在播的完成动画
                // + 撤掉预览提问卡），再干净播新的——否则快速连点会跨系统叠加。
                guard let self else { return }
                self.previewTask?.cancel()
                self.animator.reset()
                self.questionPrompt.resolve(sid: "preview")
                let name = self.store.displaySessions().first?.session.projectName ?? "pigeon"
                self.animator.trigger(CompletionItem(name: name, time: "2:34", task: "完成动画预览"))
                self.previewTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .seconds(3.2))   // 三种完成动画最长 ~2.5s
                    guard let self, !Task.isCancelled else { return }
                    self.questionPrompt.preview(project: name)
                }
            },
            previewBurnout: { [weak self] in
                // 设计稿示例：剩 8% · 25min 见底 · 距重置 4h52m → 断档 4h27m（重度）
                self?.burnoutAlert.present(remainingPct: 8, dropMinutes: 267, timeLeft: 292 * 60)
            },
            previewNotice: { [weak self] in
                self?.noticeAnimator.trigger(NoticePayload(id: "preview", title: "通知动画预览", from: "预览",
                                                           due: nil, label: nil, urgent: nil, tag: nil))
            },
            stopNotice: { [weak self] in self?.noticeAnimator.reset() },
            stripRuns: { [weak self] level in
                // 显式 self.store —— 本函数后面有个局部 `let store = self.store`，
                // 裸写 store 会被解析成那个还没声明的局部量
                guard let self else { return [] }
                return StripContent.runs(account: self.store.account,
                                         todayTokens: self.store.todayTokens ?? 0,
                                         level: level, now: Date())
            },
            refreshLayoutKeeper: { [weak self] in self?.layoutKeeper.refreshObservers() })
        // （额度条与浮窗不再互斥 —— 额度条只是菜单栏里的一格文字，抢不到浮窗的位置。
        //   浮窗的显隐见上面 panel.restoreVisibility()。）
        // 额度真的变了才重画标题（值没变不触发，见 StateStore.onAccountChanged）
        self.store.onAccountChanged = { [weak self] in self?.statusItem?.refreshStripTitle() }
        // 分钟心跳：重置时刻与倒计时随时间走。今日 token 的变化也搭这班车 —— 它变得慢，
        // 等一分钟无妨。锚点直接用 QuotaClock.minuteAnchor（额度卡片的 TimelineView 用的
        // 同一个），这样锚点将来若调整，两处会一起动，不会错开一分钟。
        let anchor = QuotaClock.minuteAnchor.timeIntervalSinceReferenceDate
        let sinceAnchor = Date().timeIntervalSinceReferenceDate - anchor
        let nextMinute = Date(timeIntervalSinceReferenceDate:
            anchor + (sinceAnchor / 60).rounded(.up) * 60)
        let heartbeat = Timer(fire: nextMinute, interval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.statusItem?.refreshStripTitle() }
        }
        RunLoop.main.add(heartbeat, forMode: .common)
        stripTimer = heartbeat
        if Self.isDevBuild {
            statusItem?.setInstallState(.devMode)
        } else if let serverError {
            statusItem?.setInstallState(.serverError(serverError))
        } else if UserDefaults.standard.bool(forKey: Self.uninstalledKey) {
            statusItem?.setInstallState(.uninstalled)
        } else {
            statusItem?.setInstallState(installer.isInstalled() ? .ok : .failed("hooks 未接入"))
        }
        updateController.startAutomaticChecks()

        // 5. 进程对账（启动立即一次，之后 5s）：扫描真实 claude 进程，
        //    没发过事件的会话也立刻显示；进程消失即转无响应/移除。
        syncProcessesNow()
        livenessTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.syncProcessesNow() }
        }

        // 5b. 窗口位置恢复：宿主 App 由会话进程的祖先链算出（同 TerminalFocus 的口径）。
        //     观察者的补挂搭 5s 存活检查的车，不新增定时器。
        layoutKeeper.hostApps = { [weak self] in
            guard let self else { return [] }
            var seen = Set<pid_t>()
            var apps: [NSRunningApplication] = []
            for s in self.store.sessions.values {
                guard let pid = s.claudePid else { continue }
                for p in ProcessScanner.ancestors(of: pid) {
                    guard let app = NSRunningApplication(processIdentifier: p),
                          app.activationPolicy == .regular else { continue }
                    if seen.insert(app.processIdentifier).inserted { apps.append(app) }
                    break
                }
            }
            return apps
        }
        layoutKeeper.start()

        // 6. 今日 token 扫描（启动即扫一次，之后 60s；detached 任务在后台线程扫，主 actor 写回）
        let scanner = DailyTokenScanner(projectsDir: claudeDir.appendingPathComponent("projects"))
        let store = self.store
        scanTask = Task.detached(priority: .utility) {
            while !Task.isCancelled {
                let tokens = scanner.scanTodayTokens()
                await MainActor.run { store.todayTokens = tokens }
                try? await Task.sleep(for: .seconds(60))
            }
        }
    }

    /// 焦点静默：用户正看着该会话的终端 tab → 不打全屏提示（菜单「焦点会话不提示」可关）。
    /// 检测最长 ~400ms（Ghostty 标记探测），不阻塞事件主流程。
    private func triggerUnlessFocused(_ session: Session, kind: String,
                                      _ fire: @escaping @MainActor (AppDelegate) -> Void) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            if TerminalFocus.suppressEnabled {
                let t0 = Date()
                let focused = await TerminalFocus.isFocused(on: session)
                DebugLog.log("trigger[\(kind)] \(session.projectName) pid=\(session.claudePid.map(String.init) ?? "nil") " +
                             "tty=\(session.tty ?? "nil") term=\(session.termProgram ?? "nil") " +
                             "focused=\(focused) dt=\(Int(Date().timeIntervalSince(t0) * 1000))ms → \(focused ? "静默" : "提示")")
                if focused { return }
            } else {
                DebugLog.log("trigger[\(kind)] \(session.projectName) 静默开关关闭 → 提示")
            }
            fire(self)
        }
    }

    /// 焦点判定诊断探针（emit 发 hook_event_name=CCHudFocusProbe 触发）
    private func runFocusProbe(_ env: Envelope) {
        let s = Session(id: "focus-probe", cwd: env.payload.cwd ?? "?",
                        transcriptPath: env.payload.transcriptPath,
                        claudePid: env.claudePid, tty: env.tty, termProgram: env.termProgram,
                        itermSessionId: env.itermSessionId)
        Task { @MainActor in
            let t0 = Date()
            let focused = await TerminalFocus.isFocused(on: s)
            DebugLog.log("probe 判定=\(focused ? "聚焦(会静默)" : "未聚焦(会提示)") " +
                         "dt=\(Int(Date().timeIntervalSince(t0) * 1000))ms " +
                         "pid=\(env.claudePid.map(String.init) ?? "nil") tty=\(env.tty ?? "nil") term=\(env.termProgram ?? "nil")")
        }
    }

    private func syncProcessesNow() {
        let store = self.store
        let keeper = self.layoutKeeper   // @MainActor 类型本身 Sendable，同 store 的捕获方式
        Task.detached(priority: .utility) {
            let procs = ProcessScanner.scan()
            await MainActor.run {
                store.syncProcesses(procs)
                // 会话表刚更新完：终端 App 重启 / 新开会话换了终端，在这里补挂观察者。
                // 纯集合比对，没变化时零 AX 调用。
                keeper.refreshObservers()
            }
        }
    }

    static let uninstalledKey = "install.userUninstalled"
    static let productionBundleID = "io.github.shiyaming.cc-hud"
    /// 开发构建判定:非生产 bundle id(swift run 的裸二进制为 nil)即视为开发实例
    static var isDevBuild: Bool { Bundle.main.bundleIdentifier != productionBundleID }

    private func runInstall(force: Bool) {
        if !force && UserDefaults.standard.bool(forKey: Self.uninstalledKey) { return }
        if force { UserDefaults.standard.set(false, forKey: Self.uninstalledKey) }
        do {
            _ = try installer.install()
            statusItem?.setInstallState(.ok)
        } catch {
            statusItem?.setInstallState(.failed(error.localizedDescription))
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        scanTask?.cancel()
        server?.stop()
    }
}
