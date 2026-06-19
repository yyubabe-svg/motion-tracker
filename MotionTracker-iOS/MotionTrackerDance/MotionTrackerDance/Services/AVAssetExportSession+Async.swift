import AVFoundation

private struct ExportSessionBox: @unchecked Sendable {
    let session: AVAssetExportSession
}

extension AVAssetExportSession {
    func exportCancellable() async throws {
        let box = ExportSessionBox(session: self)
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation {
                (continuation: CheckedContinuation<Void, Error>) in
                box.session.exportAsynchronously {
                    switch box.session.status {
                    case .completed:
                        continuation.resume()
                    case .cancelled:
                        continuation.resume(throwing: CancellationError())
                    default:
                        continuation.resume(throwing: box.session.error ?? ProcessingError.exportFailed)
                    }
                }
            }
        } onCancel: {
            box.session.cancelExport()
        }
    }
}
