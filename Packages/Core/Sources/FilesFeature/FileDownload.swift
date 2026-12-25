import Observation
import SwiftUI
import UIKit
import Domain
import DesignSystem

/// Loads one file (or a folder as ZIP) for a preview or the share sheet. The user waits for it, so it does not
/// queue behind other operations of the NAS.
@MainActor
@Observable
final class FileDownload {
    enum Purpose { case preview, share }

    struct Job: Identifiable {
        let id = UUID()
        let item: FileItem
        let purpose: Purpose
    }

    private(set) var job: Job?
    /// Holds the progress.
    private(set) var operationID: UUID?
    /// Shown by Quick Look.
    var preview: URL? {
        didSet { if let oldValue, oldValue != preview { FileScratch.remove(oldValue) } }
    }
    /// Shown by the share sheet.
    var shared: SharedFile?
    var failure: String?

    /// Another app may still be reading a shared file after the sheet closed, so it stays until the next download.
    @ObservationIgnored private var lastShared: URL?
    @ObservationIgnored private weak var center: OperationCenter?

    func start(_ item: FileItem, for purpose: Purpose, from backend: any ServerBackend, serverName: String, center: OperationCenter) {
        guard job == nil else { return }
        let job = Job(item: item, purpose: purpose)
        self.job = job
        self.center = center
        if let lastShared { FileScratch.remove(lastShared) }
        lastShared = nil
        operationID = center.enqueue(
            serverID: backend.serverID, serverName: serverName, kind: .fileDownload(path: item.path),
            title: String(localized: "Download \(item.name)"), waits: false
        ) { [weak self] progress in
            do {
                // DSM packs a folder into a ZIP archive.
                let file = try FileScratch.location(for: item.isDirectory ? "\(item.name).zip" : item.name)
                do {
                    try await backend.download(item.path, to: file, progress: progress)
                    try Task.checkCancellation()
                } catch {
                    FileScratch.remove(file)
                    throw error
                }
                await self?.finish(job, file)
            } catch {
                await self?.fail(job, BackendError(error))
                throw error
            }
        }
    }

    func cancel() {
        if let operationID { center?.cancel(operationID) }
        job = nil
    }

    private func finish(_ job: Job, _ file: URL) {
        guard self.job?.id == job.id else { return FileScratch.remove(file) }
        self.job = nil
        switch job.purpose {
        case .preview:
            preview = file
        case .share:
            lastShared = file
            shared = SharedFile(url: file)
        }
    }

    /// After a cancel another download may already be running.
    private func fail(_ job: Job, _ error: BackendError) {
        guard self.job?.id == job.id else { return }
        self.job = nil
        if error != .cancelled { failure = error.localizedDescription }
    }
}

struct SharedFile: Identifiable {
    let url: URL
    var id: URL { url }
}

/// Lies over the folder while a file is loading.
struct DownloadProgressView: View {
    let item: FileItem
    let progress: Double?
    let cancel: () -> Void

    var body: some View {
        ZStack {
            // Blocks taps on the list below.
            Color.black.opacity(0.25).ignoresSafeArea()
            card
        }
    }

    private var card: some View {
        VStack(spacing: 16) {
            Text(item.name)
                .font(.headline)
                .lineLimit(2)
                .multilineTextAlignment(.center)
            // A ZIP archive has no known size, so there is nothing to measure.
            if let progress {
                ProgressView(value: progress) {
                    EmptyView()
                } currentValueLabel: {
                    Text(item.size.map { "\(Format.percent(progress)) of \(Format.bytes($0))" } ?? "\(Format.percent(progress))")
                        .monospacedDigit()
                }
            } else {
                ProgressView()
            }
            Text("Goes on while you use another app.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Button("Cancel", role: .cancel, action: cancel)
                .buttonStyle(.bordered)
        }
        .padding(24)
        .frame(maxWidth: 320)
        .background(.regularMaterial, in: .rect(cornerRadius: 26))
        .padding(24)
        .accessibilityAddTraits(.isModal)
    }
}

/// The system share sheet ("Save to Files", AirDrop, other apps).
struct ShareSheet: UIViewControllerRepresentable {
    let file: URL

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [file], applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
