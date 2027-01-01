import CorePrimitives
import Foundation
import REEDCore

enum PlateMode: Equatable, FeatureReducer {
    case reading
    case noting(Int)

    static func reduce(_ state: inout PlateMode, action: PlateAction) {
        switch action {
        case let .note(index):
            state = .noting(index)
        case .done:
            state = .reading
        }
    }
}

enum PlateAction {
    case note(Int)
    case done
}

func plateReduce(_ mode: PlateMode, _ action: PlateAction) -> PlateMode {
    var next = mode
    PlateMode.reduce(&next, action: action)
    return next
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
