import Observation
import SwiftUI
import UIKit
import Domain
import DesignSystem

/// Loads one file (or a folder as ZIP) for a preview or the share sheet. The user waits for it, so it does not
/// go through the operation queue.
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
    private(set) var progress: Double?
    /// Shown by Quick Look.
    var preview: URL? {
        didSet { if let oldValue, oldValue != preview { FileScratch.remove(oldValue) } }
    }
    /// Shown by the share sheet.
    var shared: SharedFile?
    var failure: String?

    /// Another app may still be reading a shared file after the sheet closed, so it stays until the next download.
    @ObservationIgnored private var lastShared: URL?
    @ObservationIgnored private var task: Task<Void, Never>?

    func start(_ item: FileItem, for purpose: Purpose, from backend: any ServerBackend) {
        guard job == nil else { return }
        let job = Job(item: item, purpose: purpose)
        self.job = job
        progress = nil
        if let lastShared { FileScratch.remove(lastShared) }
        lastShared = nil
        task = Task {
            do {
                // DSM packs a folder into a ZIP archive.
                let file = try FileScratch.location(for: item.isDirectory ? "\(item.name).zip" : item.name)
                do {
                    try await backend.download(item.path, to: file) { [weak self] value in
                        Task { @MainActor [weak self] in self?.report(value, for: job.id) }
                    }
                    try Task.checkCancellation()
                } catch {
                    FileScratch.remove(file)
                    throw error
                }
                self.job = nil
                switch purpose {
                case .preview:
                    preview = file
                case .share:
                    lastShared = file
                    shared = SharedFile(url: file)
                }
            } catch {
                let mapped = BackendError(error)
                // After a cancel another download may already be running.
                if self.job?.id == job.id { self.job = nil }
                if mapped != .cancelled { failure = mapped.localizedDescription }
            }
        }
    }

    func cancel() {
        task?.cancel()
        job = nil
    }

    private func report(_ value: Double?, for id: UUID) {
        if job?.id == id { progress = value }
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
            Text("Keep the app open until the download is finished.")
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
