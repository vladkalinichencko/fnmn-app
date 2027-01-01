import Foundation
import REEDCore

enum PlateMode: Equatable {
    case reading
    case noting(Int)
}

enum PlateAction {
    case note(Int)
    case done
}

func plateReduce(_ mode: PlateMode, _ action: PlateAction) -> PlateMode {
    switch action {
    case let .note(index):
        .noting(index)
    case .done:
        .reading
    }
}


@MainActor
protocol PlateHost: AnyObject {
    func plateTarget(for blockIndex: Int) -> AnnotationTarget
    func sendPlate(_ action: PlateAction)
    func sendReadThrough(_ blockIndex: Int?)
    func seekNarration(at blockIndex: Int, fraction: Double)
}

extension PlateHost {
    func sendReadThrough(_ blockIndex: Int?) {
    }

    func seekNarration(at blockIndex: Int, fraction: Double) {
    }
}


struct NoteEdit: Equatable {
    private(set) var saved: String
    private(set) var draft: String
    private(set) var isEditing = false

    init(saved: String) {
        self.saved = saved
        self.draft = saved
    }

    mutating func begin() {
        isEditing = true
    }

    mutating func type(_ text: String) {
        draft = text
    }

    mutating func arrived(_ note: String) {
        guard !isEditing || draft == saved else {
            return
        }
        saved = note
        draft = note
    }

    mutating func finish() -> String? {
        isEditing = false
        guard draft != saved else {
            return nil
        }
        saved = draft
        return saved
    }

    mutating func abandon() -> String? {
        guard isEditing else {
            return nil
        }
        return finish()
    }
}
