import CompareKit
import Foundation
@testable import SvnDockFeatures
import Testing
import TestSupport

@MainActor
struct MergeEditingTests {
    @Test func undoesAndRedoesEachBlockDecisionAndBothOrders() async throws {
        let fixture = try await Sandbox().fixture(.mergeLayout, small: true)
        let app = try await writeFixtureApp([fixture])
        let copy = try #require(app.selected)
        let model = try await openEditor(in: copy)
        let block = try #require(model.currentBlock)
        for choice in [MergeChoice.mine, .theirs, .mineThenTheirs, .theirsThenMine] {
            model.resolve(with: choice)
            #expect(model.document?.blocks[block].resolution == choice.resolution)
            #expect(model.remainingCount == 1)
            model.undoManager.undo()
            #expect(model.remainingCount == 2)
            model.undoManager.redo()
            #expect(model.document?.blocks[block].resolution == choice.resolution)
            model.undoManager.undo()
        }

        model.editBlock()
        #expect(model.blockEdit?.text.contains("use local policy") == true)
        model.setBlockText("reviewed")
        model.finishBlockEdit()
        #expect(model.document?.resultLines(in: block) == ["reviewed"])
        model.undoManager.undo()
        #expect(model.remainingCount == 2)
        model.undoManager.redo()
        #expect(model.document?.resultLines(in: block) == ["reviewed"])
        #expect(model.remainingCount == 1)

        let automatic = try #require(model.document?.blocks.firstIndex { $0.kind == .theirsOnly })
        let original = model.document?.resultLines(in: automatic)
        model.editBlock(automatic)
        model.setBlockText("updated automatic result")
        model.finishBlockEdit()
        #expect(model.document?.resultLines(in: automatic) == ["updated automatic result"])
        #expect(model.automaticCount == 2 && model.remainingCount == 1)
        model.undoManager.undo()
        #expect(model.document?.resultLines(in: automatic) == original)
        model.undoManager.redo()
        #expect(model.document?.resultLines(in: automatic) == ["updated automatic result"])

        for choice in [MergeChoice.theirs, .mine] {
            model.resolveAll(with: choice)
            #expect(model.remainingCount == 0)
            #expect(model.document?.blocks[block].resolution == choice.resolution)
            model.undoManager.undo()
            #expect(model.remainingCount == 1)
            model.undoManager.redo()
            #expect(model.remainingCount == 0)
            model.undoManager.undo()
        }
    }

    @Test func discardsFreeEditsOnlyAfterAskingAndRetainsBlockChoices() async throws {
        let fixture = try await Sandbox().fixture(.mergeLayout, small: true)
        let app = try await writeFixtureApp([fixture])
        let copy = try #require(app.selected)
        let model = try await openEditor(in: copy)
        model.resolve(with: .mine)
        model.setMode(.free)
        await model.waitForEditor()
        let original = try #require(model.freeEdit?.result)
        #expect(model.hasConflictMarkers)
        model.setFreeText("reviewed result\n")
        #expect(!model.hasConflictMarkers)
        model.undoManager.undo()
        #expect(model.freeEdit?.result == original)
        model.undoManager.redo()
        #expect(model.freeEdit?.result == "reviewed result\n")
        model.setMode(.blocks)
        #expect(model.confirmation == .leaveFreeEditing)
        model.cancelConfirmation()
        #expect(model.mode == .free)
        model.setMode(.blocks)
        model.confirmDiscard()
        #expect(model.freeEdit == nil)
        #expect(model.remainingCount == 1)
        model.requestClose()
        #expect(model.confirmation == .close)
        model.confirmDiscard()
        #expect(!model.isPresented)
    }

    @Test func treatsAHeadingUnderlineAsFileContentAndALeftoverSeparatorAsAMarker() throws {
        func document(_ line: String) throws -> TextDocument {
            try TextDocument.decode(Data("Summary\n=======\n\(line)\n".utf8))
        }
        var merged = ThreeWayMerge.merge(base: try document("base"), mine: try document("mine"), theirs: try document("theirs"))
        let marked = merged.resultLines(markingUnresolved: true)
        #expect(marked == ["Summary", "=======", "<<<<<<< .mine", "mine", "||||||| .base", "base", "=======", "theirs",
                           ">>>>>>> .theirs"])
        let own = MergeModel.ownSeparators(in: marked, of: merged)
        #expect(own == 1)
        func hasMarkers(_ lines: [String]) -> Bool {
            MergeModel.containsConflictMarkers(lines.joined(separator: "\r\n"), ownSeparators: own)
        }
        #expect(hasMarkers(marked))
        #expect(hasMarkers(["Summary", "=======", "mine", "=======", "theirs"]))
        #expect(hasMarkers(["Summary", "=======", "mine", ">>>>>>> .theirs"]))
        #expect(!hasMarkers(["Summary", "=======", "mine", "theirs"]))
        #expect(!hasMarkers(["Summary", "mine"]))

        merged.resolveAll(with: .theirs)
        let resolved = merged.resultLines(markingUnresolved: true)
        #expect(resolved == ["Summary", "=======", "theirs"])
        #expect(MergeModel.ownSeparators(in: resolved, of: merged) == 1)
    }

    private func openEditor(in copy: WorkingCopyModel) async throws -> MergeModel {
        copy.showConflict(.init("src/Rules.txt"))
        await copy.conflict.waitForDescription()
        copy.openConflictResolution()
        await copy.merge.waitForContent()
        _ = try #require(copy.merge.display)
        return copy.merge
    }
}
