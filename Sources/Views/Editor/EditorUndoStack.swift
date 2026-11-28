// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI

/// Crop parameters tracked in the editor's unified undo/redo timeline.
struct EditorCropState: Equatable {
    var topCropFraction: Float
    var bottomCropFraction: Float
    var headerMode: HeaderKeepMode
    var keepFooter: Bool
}

/// Complete reversible edit snapshot combining crop and markup/beautify state.
struct EditorStateSnapshot: Equatable {
    var crop: EditorCropState
    var markup: EditorMarkupState
}

/// Bounded linear undo/redo history for the unified edit session.
struct EditorUndoStack {
    private var snapshots: [EditorStateSnapshot] = []
    private var cursor: Int = -1

    var canUndo: Bool { cursor > 0 }
    var canRedo: Bool { cursor >= 0 && cursor < snapshots.count - 1 }

    /// Clears prior history and seeds the initial baseline snapshot.
    mutating func reset(to snapshot: EditorStateSnapshot) {
        snapshots = [snapshot]
        cursor = 0
    }

    /// Appends `snapshot` if it differs from the current state, discarding any redo branch.
    mutating func record(_ snapshot: EditorStateSnapshot) {
        guard cursor >= 0, snapshots.indices.contains(cursor) else {
            reset(to: snapshot)
            return
        }
        guard snapshots[cursor] != snapshot else { return }
        if cursor < snapshots.count - 1 {
            snapshots.removeSubrange((cursor + 1)...)
        }
        snapshots.append(snapshot)
        cursor = snapshots.count - 1
    }

    /// Steps backward one snapshot and returns it, or `nil` if already at the baseline.
    mutating func undo() -> EditorStateSnapshot? {
        guard canUndo else { return nil }
        cursor -= 1
        return snapshots[cursor]
    }

    /// Steps forward one snapshot and returns it, or `nil` if at the newest state.
    mutating func redo() -> EditorStateSnapshot? {
        guard canRedo else { return nil }
        cursor += 1
        return snapshots[cursor]
    }
}

struct OutputCropParams: Equatable {
    let top: Float
    let bottom: Float
}

struct EditSessionSnapshot {
    let restore: StitchViewModel.EditRestoreSnapshot
    let cropState: EditorCropState
    let imageIDs: [UUID]
    let markup: EditorMarkupState
}

struct PreviewIndexBox: Identifiable {
    let index: Int
    var id: Int { index }
}

/// Consolidates iOS 16 `.onChange` observers for `StitchEditorView` so the main view stays concise.
struct EditorObserverModifier: ViewModifier {
    let isEditMode: Bool
    let editTab: EditorPrimaryTab
    let cropTab: CropAdjustTab
    let activeMarkupTool: EditorTool?
    @ObservedObject var model: StitchViewModel
    let markup: EditorMarkupState
    let onEditModeChanged: (Bool) -> Void
    let onCropDirtyCheck: () -> Void
    let onResultChanged: (UUID?) -> Void
    let onImagesChanged: () -> Void
    let onStitchingFinished: (Bool) -> Void
    let onRecordUndo: () -> Void
    let onAutoRedactContextChanged: () -> Void

    func body(content: Content) -> some View {
        content
            .onChange(of: isEditMode) { onEditModeChanged($0); onAutoRedactContextChanged() }
            .onChange(of: editTab) { if $0 != .crop { onCropDirtyCheck() }; onAutoRedactContextChanged() }
            .onChange(of: cropTab) { if $0 == .segments { onCropDirtyCheck() } }
            .onChange(of: activeMarkupTool) { _ in onAutoRedactContextChanged() }
            .onChange(of: markup.redactMode) { _ in onAutoRedactContextChanged() }
            .onChange(of: model.result?.id) { onResultChanged($0) }
            .onChange(of: model.images.map(\.id)) { _ in onImagesChanged() }
            .onChange(of: model.isStitching) { onStitchingFinished($0) }
            .onChange(of: markup.strokes) { _ in onRecordUndo() }
            .onChange(of: markup.stickers) { _ in onRecordUndo() }
            .onChange(of: markup.autoRedactRegions) { _ in onRecordUndo() }
            .onChange(of: markup.autoRedactStyle) { _ in onRecordUndo() }
            .onChange(of: markup.beautifyCornerRadius) { _ in onRecordUndo() }
            .onChange(of: markup.beautifyShadow) { _ in onRecordUndo() }
            .onChange(of: markup.beautifyFrame) { _ in onRecordUndo() }
            .onChange(of: markup.beautifyBackground) { _ in onRecordUndo() }
            .onChange(of: model.headerMode) { _ in onRecordUndo() }
            .onChange(of: model.keepFooter) { _ in onRecordUndo() }
    }
}
