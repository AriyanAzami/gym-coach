import GymCoachCore
import SwiftUI
import UIKit

@MainActor
final class AppModel {
    static let shared = AppModel()

    let web: WebController
    let calendar: CalendarPlanModel
    let health: HealthSyncModel
    let router: AppRouter
    let training: TrainingStore
    let today: TodayModel
    let log: LogModel
    let progress: ProgressModel
    let watchSync: WatchSync
    private let network: NetworkWatcher

    init() {
        let web = WebController(appURL: AppConfig.webAppURL)
        let bridge = SessionBridge(host: web, refreshTransport: URLSessionTransport())
        let tokenProvider: @MainActor () async throws -> SessionToken = { try await bridge.currentToken() }
        let makeREST: @MainActor (String) -> SupabaseREST = { SupabaseREST(config: AppConfig.supabase, accessToken: $0) }
        let router = AppRouter()
        let healthSource = HealthKitSource()
        let storageDir = TrainingStore.storageDirectory()
        let training = TrainingStore(
            backend: SupabaseTrainingBackend(tokenProvider: tokenProvider, makeREST: makeREST),
            storageDirectory: storageDir
        )
        let today = TodayModel(store: training)
        let watchSync = WatchSync(
            training: training,
            today: today,
            inboxURL: WatchSessionInbox.defaultURL(in: storageDir)
        )

        self.web = web
        self.router = router
        self.training = training
        self.today = today
        self.watchSync = watchSync
        log = LogModel(
            store: training,
            alerts: NotificationRestAlerts(),
            health: healthSource,
            liveActivity: ActivityKitRestLiveActivityController(),
            watchWorkout: { [weak watchSync] date in watchSync?.workoutSummary(for: date) }
        )
        progress = ProgressModel(store: training, health: healthSource)
        network = NetworkWatcher { training.flushSoon() }
        calendar = CalendarPlanModel(
            source: EventKitCalendarSource(),
            defaults: .standard,
            tokenProvider: tokenProvider,
            makeREST: makeREST,
            onSaved: {
                web.reload()
                Task { await training.load() }
            },
            reloadWebApp: { web.reload() }
        )
        health = HealthSyncModel(
            source: healthSource,
            tokenProvider: tokenProvider,
            makeREST: makeREST,
            webAppURL: AppConfig.webAppURL,
            openInWebView: {
                web.load($0)
                router.reveal(.coach)
            },
            reloadWebApp: { web.reload() }
        )
    }
}

enum Panel: String, Identifiable {
    case calendar
    case health
    #if DEBUG
    case gallery
    #endif

    var id: String { rawValue }
}

struct RootView: View {
    let app: AppModel
    @State private var panel: Panel?
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        let router = app.router
        TabView(selection: Binding(get: { router.tab }, set: { router.select($0) })) {
            Tab("Today", systemImage: "sun.max", value: AppTab.today) {
                NavigationStack {
                    TodayView(
                        model: app.today,
                        onBanner: { handle($0) },
                        onOpenWeb: { router.open($0) },
                        onOpenVolume: {
                            app.progress.section = .volume
                            router.select(.progress)
                        },
                        onReloadWeb: { app.web.reload() }
                    )
                    .toolbar { tools }
                }
            }
            Tab("Log", systemImage: "checklist", value: AppTab.log) {
                NavigationStack {
                    LogView(
                        model: app.log,
                        onOpenToday: { router.select(.today) },
                        pendingWatchSummaries: app.watchSync.pendingSummaries,
                        watchImportProblem: app.watchSync.inbox.lastError,
                        watchImportNotice: app.watchSync.inbox.lastNotice,
                        onDismissWatchNotice: { app.watchSync.inbox.dismissNotice() },
                        onConfirmWatch: { id in _ = await app.watchSync.confirmPending(id) },
                        onDismissWatch: { id in app.watchSync.dismissPending(id) }
                    )
                    .toolbar { tools }
                }
            }
            Tab("Block", systemImage: "square.grid.2x2", value: AppTab.block) {
                webTab("Block")
            }
            Tab("Progress", systemImage: "chart.line.uptrend.xyaxis", value: AppTab.progress) {
                NavigationStack {
                    ProgressScreenView(
                        model: app.progress,
                        onOpenSessionInLog: { sessionID in
                            router.select(.log)
                            Task { await app.log.open(sessionID, finishing: false) }
                        }
                    )
                    .toolbar { tools }
                }
            }
            Tab("Coach", systemImage: "text.bubble", value: AppTab.coach) {
                webTab("Coach")
            }
        }
        .tabBarMinimizeBehavior(router.tab == .log ? .never : .onScrollDown)
        .tabViewBottomAccessory {
            SessionAccessory(
                today: app.today,
                log: app.log,
                onStart: { start() },
                onOpenLog: { router.select(.log) }
            )
        }
        .sheet(item: $panel) { panel in
            switch panel {
            case .calendar: CalendarPlanView(model: app.calendar)
            case .health: HealthSyncView(model: app.health)
            #if DEBUG
            case .gallery: DesignGallery()
            #endif
            }
        }
        .onChange(of: router.webRequest) { _, request in
            if let request { app.web.show(request.section) }
        }
        .onChange(of: router.tab) { _, _ in
            updateIdleTimer()
        }
        .onChange(of: app.training.detail?.session.isOpen) { _, _ in
            updateIdleTimer()
        }
        .onChange(of: app.training.revision) { _, _ in
            app.watchSync.syncTodayPlan()
        }
        .onChange(of: scenePhase) { _, phase in
            updateIdleTimer()
            guard phase == .active else { return }
            app.log.syncRest()
            Task {
                await app.training.flush()
                await app.training.load()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in
            app.training.handleSignificantTimeChange()
            Task { await app.training.load() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange)) { _ in
            app.training.handleSignificantTimeChange()
            Task { await app.training.load() }
        }
        .background(
            WebParkingView(controller: app.web, active: router.tab.section == nil)
                .frame(width: 1, height: 1)
                .opacity(0.001)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        )
        .task {
            updateIdleTimer()
            await app.training.load()
            app.watchSync.syncTodayPlan()
        }
    }

    private func updateIdleTimer() {
        let keepAwake = scenePhase == .active
            && app.router.tab == .log
            && app.training.detail?.session.isOpen == true
        UIApplication.shared.isIdleTimerDisabled = keepAwake
    }

    private func webTab(_ title: String) -> some View {
        NavigationStack {
            WebView(controller: app.web)
                .overlay {
                    if let error = app.web.loadError {
                        LoadErrorView(message: error) { app.web.reload() }
                    }
                }
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { tools }
        }
    }

    @ToolbarContentBuilder
    private var tools: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                Button("Plan from Calendar", systemImage: "calendar") { panel = .calendar }
                Button("Health sync", systemImage: "heart.text.square") { panel = .health }
                Button("Settings", systemImage: "gearshape") { app.router.open(.settings) }
                Divider()
                Button("Reload", systemImage: "arrow.clockwise") {
                    app.web.reload()
                    Task { await app.training.load() }
                }
                #if DEBUG
                Button("Design gallery", systemImage: "swatchpalette") { panel = .gallery }
                #endif
            } label: {
                Label("Tools", systemImage: "ellipsis.circle")
            }
        }
    }

    private func start() {
        Task {
            if await app.today.start() != nil { app.router.select(.log) }
        }
    }

    private func handle(_ action: TodayBanner.Action) {
        switch action {
        case .finish(let sessionID):
            app.router.select(.log)
            Task { await app.log.open(sessionID, finishing: true) }
        case .openWeb(let section):
            app.router.open(section)
        }
    }
}

struct LoadErrorView: View {
    let message: String
    let retry: () -> Void

    var body: some View {
        ContentUnavailableView {
            Label("Can't reach Gym Coach", systemImage: "wifi.exclamationmark")
        } description: {
            Text(message)
        } actions: {
            Button("Retry", action: retry)
                .buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.background)
    }
}
