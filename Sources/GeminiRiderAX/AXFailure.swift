public enum AXFailure: Int, Error {
    case permissionDenied = 10
    case screenLocked = 11
    case taskModeUnavailable = 12
    case renameSkipped = 14
}
