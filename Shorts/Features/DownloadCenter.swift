import Foundation
import Photos
import UIKit

/// Descargas a Fotos (ítem 14): baja el archivo progresivo del
/// ítem (Instagram: el MP4 de su CDN, ya en la mejor rendición que
/// sirve el puente; YouTube: el progresivo del documento de watch
/// de sousvide) y lo añade a la biblioteca de Fotos con el permiso
/// de «solo añadir». Lo que solo existe como HLS adaptable NO se
/// puede guardar como archivo normal — `AVAssetDownloadTask` solo
/// crea activos protegidos para la propia app — así que la fuente
/// devuelve nil y aquí se dice tal cual, sin fingir la descarga.
@MainActor
final class DownloadCenter: NSObject, ObservableObject {
    enum State: Equatable {
        case idle
        case downloading(Double)
        case done
        case failed(String)
    }

    @Published private(set) var states: [String: State] = [:]
    /// Mensaje breve para la raíz («Guardado en Fotos» o el motivo
    /// de un fallo): se enseña unos segundos y se va solo.
    @Published var toast: String?

    private var session: URLSession!
    private var toastTask: Task<Void, Never>?

    override init() {
        super.init()
        session = URLSession(configuration: .default, delegate: self, delegateQueue: nil)
    }

    func state(for id: String) -> State { states[id] ?? .idle }

    func start(item: ShortItem, source: ShortSource) {
        if case .downloading = state(for: item.id) { return }
        states[item.id] = .downloading(0)
        Task { [weak self] in
            guard let self else { return }
            do {
                guard let url = try await source.progressiveDownloadURL(item) else {
                    self.fail(item.id, "Este video no tiene archivo descargable: solo está como HLS adaptable.")
                    return
                }
                let task = self.session.downloadTask(with: url)
                task.taskDescription = item.id
                task.resume()
            } catch {
                if error.isCancellation {
                    self.states[item.id] = .idle
                } else {
                    self.fail(item.id, ShortsFeedModel.message(for: error) ?? "La descarga falló.")
                }
            }
        }
    }

    private func fail(_ id: String, _ message: String) {
        states[id] = .failed(message)
        showToast(message)
    }

    private func showToast(_ message: String) {
        toast = message
        toastTask?.cancel()
        toastTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_600_000_000)
            guard !Task.isCancelled else { return }
            self?.toast = nil
        }
    }

    /// Guarda el archivo bajado en Fotos (permiso de solo añadir,
    /// pedido en el primer uso).
    private func saveToPhotos(fileURL: URL) async -> Bool {
        let status = await withCheckedContinuation { continuation in
            PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
                continuation.resume(returning: status)
            }
        }
        guard status == .authorized || status == .limited else { return false }
        return await withCheckedContinuation { continuation in
            PHPhotoLibrary.shared().performChanges({
                let request = PHAssetCreationRequest.forAsset()
                request.addResource(with: .video, fileURL: fileURL, options: nil)
            }) { success, _ in
                continuation.resume(returning: success)
            }
        }
    }
}

extension DownloadCenter: URLSessionDownloadDelegate {
    nonisolated func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        guard let id = downloadTask.taskDescription else { return }
        // El archivo temporal muere al volver de este método: se
        // mueve fuera antes de seguir en async.
        let target = FileManager.default.temporaryDirectory
            .appendingPathComponent("shorts-\(id)-\(UUID().uuidString).mp4")
        do {
            try FileManager.default.moveItem(at: location, to: target)
        } catch {
            Task { @MainActor [weak self] in
                self?.fail(id, "La descarga no se pudo guardar.")
            }
            return
        }
        Task { @MainActor [weak self] in
            guard let self else { return }
            let saved = await self.saveToPhotos(fileURL: target)
            try? FileManager.default.removeItem(at: target)
            if saved {
                self.states[id] = .done
                self.showToast("Guardado en Fotos")
                Task { [weak self] in
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                    if self?.states[id] == .done { self?.states[id] = .idle }
                }
            } else {
                self.fail(id, "Sin permiso para añadir a Fotos o el guardado falló.")
            }
        }
    }

    nonisolated func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        guard let id = downloadTask.taskDescription, totalBytesExpectedToWrite > 0 else { return }
        let fraction = Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)
        Task { @MainActor [weak self] in
            self?.states[id] = .downloading(min(max(fraction, 0), 1))
        }
    }

    nonisolated func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        guard let error, let id = task.taskDescription else { return }
        if (error as NSError).code == NSURLErrorCancelled { return }
        Task { @MainActor [weak self] in
            // P1 (v0.1.4): sin el localizedDescription crudo.
            self?.fail(id, "La descarga falló. Inténtalo de nuevo.")
        }
    }
}
