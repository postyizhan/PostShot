// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI
import Observation
import Photos

/// Drives the Tailor-style auto-discovery flow: request read access, fetch screenshots, cluster
/// them into sessions, and load a session's full-resolution frames into `StitchViewModel`.
@MainActor
@Observable
final class AutoStitchViewModel {

    enum DiscoveryState: Equatable {
        case idle
        case loading
        case denied
        case failed(String)
        case empty
        case loaded([ScreenshotGrouping.ScreenshotSession])
    }

    private(set) var state: DiscoveryState = .idle {
        didSet {
            if case .loaded(let sessions) = state {
                daySections = SessionDaySection.grouped(from: sessions)
            } else {
                daySections = []
            }
        }
    }
    private(set) var daySections: [SessionDaySection] = []
    var isPreparingSession = false
    var isShowingError = false
    private(set) var errorMessage: String?

    @ObservationIgnored private var discoverTask: Task<Void, Never>?
    @ObservationIgnored private var discoverGeneration: UInt64 = 0

    func discover() async {
        discoverTask?.cancel()
        discoverGeneration &+= 1
        let generation = discoverGeneration
        if case .loaded = state {
            // Keep existing gallery visible during refresh.
        } else {
            state = .loading
        }
        let task = Task { [weak self] in
            guard let self else { return }
            await self.runDiscovery(generation: generation)
        }
        discoverTask = task
        await task.value
    }

    private func runDiscovery(generation: UInt64) async {
        defer {
            if generation == discoverGeneration {
                discoverTask = nil
            }
        }
        do {
            let metas = try await ScreenshotLibrary.fetchScreenshotMetas()
            guard generation == discoverGeneration, !Task.isCancelled else { return }
            let sessions = ScreenshotGrouping.group(metas)
            state = sessions.isEmpty ? .empty : .loaded(sessions)
        } catch is CancellationError {
            return
        } catch ScreenshotLibrary.LibraryError.authorizationDenied {
            guard generation == discoverGeneration, !Task.isCancelled else { return }
            state = .denied
        } catch {
            guard generation == discoverGeneration, !Task.isCancelled else { return }
            let message = error.localizedDescription
            state = .failed(message.isEmpty ? "无法读取相册截图，请稍后重试。" : message)
        }
    }

    /// Loads a session's full-resolution frames and returns a model seeded for review and stitch.
    func makeStitchModel(for session: ScreenshotGrouping.ScreenshotSession) async -> StitchViewModel? {
        guard !isPreparingSession else { return nil }
        isPreparingSession = true
        defer { isPreparingSession = false }

        let ids = session.items.map(\.id)
        let results = await ScreenshotImageLoader.loadImageData(for: ids)
        let failures = results.filter { $0.data == nil }
        guard failures.isEmpty else {
            presentLoadFailure(indices: failures.map(\.sourceIndex))
            return nil
        }

        do {
            let prepared = try await Task.detached(priority: .userInitiated) {
                try Self.prepareFrames(from: results)
            }.value
            let model = StitchViewModel(autoSuggestCrop: true)
            model.load(decodedImages: prepared.0)
            model.applyDetectedFixedBarCrop(top: prepared.1.top, bottom: prepared.1.bottom)
            model.notePreExcluded(indices: prepared.2)
            return model
        } catch {
            present(error: "这组截图解码失败，请重试或改用手动选图拼接。")
            return nil
        }
    }

    nonisolated private static func prepareFrames(
        from results: [ScreenshotImageLoader.Result]
    ) throws -> ([SelectedImage], (top: Float, bottom: Float), [Int]) {
        let original = try results.map { result -> SelectedImage in
            guard let data = result.data else { throw ImageLoadError.decodeFailed }
            return try ImageDecoder.decode(
                data,
                orientation: result.orientation,
                assetIdentifier: result.sourceID
            )
        }
        let sourceImages = original.map(\.cgImage)
        let initialCrop = FixedBarDetector.detectFractions(sourceImages)
        let recoveredOrder = ScreenshotSequenceOrderer.order(
            images: sourceImages,
            topCropFraction: initialCrop.top,
            bottomCropFraction: initialCrop.bottom
        )
        let ordered = recoveredOrder.map { order in order.map { original[$0] } } ?? original
        let excluded: [Int]
        if let order = recoveredOrder, order.count < original.count {
            let kept = Set(order)
            excluded = original.indices.filter { !kept.contains($0) }
        } else {
            excluded = []
        }
        let finalCrop = excluded.isEmpty
            ? initialCrop
            : FixedBarDetector.detectFractions(ordered.map(\.cgImage))
        return (ordered, finalCrop, excluded)
    }

    private func presentLoadFailure(indices: [Int]) {
        let positions = indices.map { String($0 + 1) }.joined(separator: "、")
        present(error: "第 \(positions) 张截图加载失败。为避免改变相邻关系，未开始拼接。")
    }

    private func present(error: String) {
        errorMessage = error
        isShowingError = true
    }
}

/// Day bucket used to group auto-discovered screenshot sessions on the home gallery.
struct SessionDaySection: Identifiable {
    let id: String
    let title: String
    let sessions: [ScreenshotGrouping.ScreenshotSession]

    static func grouped(
        from sessions: [ScreenshotGrouping.ScreenshotSession]
    ) -> [SessionDaySection] {
        let calendar = Calendar.current
        var today: [ScreenshotGrouping.ScreenshotSession] = []
        var yesterday: [ScreenshotGrouping.ScreenshotSession] = []
        var earlier: [ScreenshotGrouping.ScreenshotSession] = []

        for session in sessions {
            if calendar.isDateInToday(session.startDate) {
                today.append(session)
            } else if calendar.isDateInYesterday(session.startDate) {
                yesterday.append(session)
            } else {
                earlier.append(session)
            }
        }

        return [
            SessionDaySection(id: "today", title: "今天", sessions: today),
            SessionDaySection(id: "yesterday", title: "昨天", sessions: yesterday),
            SessionDaySection(id: "earlier", title: "更早", sessions: earlier),
        ].filter { !$0.sessions.isEmpty }
    }
}
