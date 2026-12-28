import GeminiRiderCore

struct RouteDecision {
    let policy: Route
    let previous: Backend?
    let headless: Headless

    var attemptApp: Bool {
        switch policy {
        case .appOnly: true
        case .autoFallback: previous == nil || previous == .app
        case .headlessOnly: false
        }
    }

    func select(after failure: Fallback?) throws -> Backend {
        if attemptApp {
            guard let failure else { return .app }
            if policy == .appOnly { throw failure }
        }
        return try headless.choose(preferred: previous)
    }
}
