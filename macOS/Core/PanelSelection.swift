import Foundation

/// An unset selection follows question arrival order, regardless of answer completion order.
public struct PanelSelection {
    private var selectedID: UUID?
    private var editingID: UUID?

    public init() {}

    public var followsLatest: Bool { selectedID == nil }

    public func index(in questions: [QuestionRow]) -> Int? {
        if let id = editingID ?? selectedID {
            return questions.firstIndex { $0.id == id }
        }
        return questions.indices.last
    }

    public mutating func move(by step: Int, in questions: [QuestionRow]) {
        guard editingID == nil, let current = index(in: questions),
              (-1...1).contains(step), questions.indices.contains(current + step) else { return }
        selectedID = questions[current + step].id
    }

    public mutating func beginEditing(in questions: [QuestionRow]) {
        if let index = index(in: questions) { editingID = questions[index].id }
    }

    public mutating func endEditing() {
        editingID = nil
    }

    public mutating func followLatest() {
        selectedID = nil
    }
}
