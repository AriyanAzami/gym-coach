import GymCoachCore
import SwiftUI

@MainActor
final class AppModel {
    static let shared = AppModel()

    let web: WebController
    let calendar: CalendarPlanModel
    let health: HealthSyncModel

    init() {
        let web = WebController(appURL: AppConfig.webAppURL)
        let bridge = SessionBridge(host: web)
        let tokenProvider: @MainActor () async throws -> SessionToken = { try await bridge.currentToken() }
        let makeREST: @MainActor (String) -> SupabaseREST = { SupabaseREST(config: AppConfig.supabase, accessToken: $0) }

        self.web = web
        calendar = CalendarPlanModel(
            source: EventKitCalendarSource(),
            defaults: .standard,
            tokenProvider: tokenProvider,
            makeREST: makeREST,
            onSaved: { web.reload() },
            reloadWebApp: { web.reload() }
        )
        health = HealthSyncModel(
            source: HealthKitSource(),
            tokenProvider: tokenProvider,
            makeREST: makeREST,
            webAppURL: AppConfig.webAppURL,
            openInWebView: { web.load($0) },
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

    var body: some View {
        NavigationStack {
            WebView(controller: app.web)
                .overlay {
                    if let error = app.web.loadError {
                        LoadErrorView(message: error) { app.web.reload() }
                    }
                }
                .navigationTitle("Gym Coach")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Menu {
                            Button("Plan from Calendar", systemImage: "calendar") { panel = .calendar }
                            Button("Health sync", systemImage: "heart.text.square") { panel = .health }
                            Divider()
                            Button("Reload", systemImage: "arrow.clockwise") { app.web.reload() }
                            #if DEBUG
                            Button("Design gallery", systemImage: "swatchpalette") { panel = .gallery }
                            #endif
                        } label: {
                            Label("Tools", systemImage: "ellipsis.circle")
                        }
                    }
                }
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
