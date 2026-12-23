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

    /// Replaces the current cursor snapshot in place (e.g. after coordinate remapping).
    mutating func replaceCurrent(with snapshot: EditorStateSnapshot) {
        guard cursor >= 0, snapshots.indices.contains(cursor) else { return }
        snapshots[cursor] = snapshot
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

/// Consolidates `.onChange` observers for `StitchEditorView` so the main view stays concise.
struct EditorObserverModifier: ViewModifier {
    let isEditMode: Bool
    let editTab: EditorPrimaryTab
    let cropTab: CropAdjustTab
    let activeMarkupTool: EditorTool
    var model: StitchViewModel
    let onEditModeChanged: (Bool) -> Void
    let onCropDirtyCheck: () -> Void
    let onResultChanged: (UUID?) -> Void
    let onImagesChanged: () -> Void
    let onStitchingFinished: (Bool) -> Void
    let onMarkupRemapped: () -> Void
    let onRecordUndo: () -> Void
    let onAutoRedactContextChanged: () -> Void

    func body(content: Content) -> some View {
        let withSession = applySessionObservers(content)
        let withMarkup = applyMarkupObservers(withSession)
        return applyModelObservers(withMarkup)
    }

    private func applySessionObservers<V: View>(_ content: V) -> some View {
        content
            .onChange(of: isEditMode) { _, value in
                onEditModeChanged(value)
                onAutoRedactContextChanged()
            }
            .onChange(of: editTab) { _, value in
                if value != .crop { onCropDirtyCheck() }
                onAutoRedactContextChanged()
            }
            .onChange(of: cropTab) { _, value in
                if value == .segments { onCropDirtyCheck() }
            }
            .onChange(of: activeMarkupTool) { onAutoRedactContextChanged() }
            .onChange(of: model.markup.redactMode) { onAutoRedactContextChanged() }
            .onChange(of: model.result?.id) { _, value in onResultChanged(value) }
            .onChange(of: model.images.map(\.id)) { onImagesChanged() }
            .onChange(of: model.isStitching) { _, value in onStitchingFinished(value) }
    }

    private func applyMarkupObservers<V: View>(_ content: V) -> some View {
        content
            .onChange(of: model.markup.autoRedactStyle) { onRecordUndo() }
            .onChange(of: model.markup.beautifyCornerRadius) { onRecordUndo() }
            .onChange(of: model.markup.beautifyShadow) { onRecordUndo() }
            .onChange(of: model.markup.beautifyFrame) { onRecordUndo() }
            .onChange(of: model.markup.beautifyBackground) { onRecordUndo() }
            .onChange(of: model.markup.autoRedactRegions.map(\.isEnabled)) { onRecordUndo() }
    }

    private func applyModelObservers<V: View>(_ content: V) -> some View {
        content
            .onChange(of: model.headerMode) { onRecordUndo() }
            .onChange(of: model.keepFooter) { onRecordUndo() }
            .onChange(of: model.markupRemapGeneration) { onMarkupRemapped() }
    }
}
