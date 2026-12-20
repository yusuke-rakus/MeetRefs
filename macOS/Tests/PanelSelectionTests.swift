import MeetDocsCore
import Testing

@Test func panelFollowsQuestionOrderWhenAnswersCompleteOutOfOrder() {
    let selection = PanelSelection()
    var questions: [QuestionRow] = []
    #expect(selection.index(in: questions) == nil)
    questions.append(panelQuestion("先"))
    #expect(selection.index(in: questions) == 0)
    questions.append(panelQuestion("後"))
    questions[1].finish(.success(Answer(summary: "後の回答", source: nil)), now: .now)
    questions[0].finish(.failure(.timeout), now: .now)
    #expect(selection.index(in: questions) == 1)
}

@Test func panelKeepsTheSelectedQuestionUntilReturningToLatest() {
    var selection = PanelSelection()
    var questions = [panelQuestion("先"), panelQuestion("後")]
    selection.move(by: 1, in: questions)
    #expect(selection.followsLatest)
    selection.move(by: -1, in: questions)
    selection.move(by: -1, in: questions)
    questions.append(panelQuestion("新着"))
    #expect(selection.index(in: questions) == 0)
    selection.move(by: 1, in: questions)
    #expect(selection.index(in: questions) == 1)
    #expect(selection.index(in: [panelQuestion("別の会議")]) == nil)
    selection.followLatest()
    #expect(selection.index(in: questions) == 2)
    #expect(selection.followsLatest)
}

@Test func panelKeepsAnEditBoundToItsAnswerAndRestoresFollowingMode() {
    var selection = PanelSelection()
    var questions = [panelQuestion("編集中")]
    selection.beginEditing(in: questions)
    questions.append(panelQuestion("新着"))
    selection.move(by: 1, in: questions)
    #expect(selection.index(in: questions) == 0)
    selection.endEditing()
    #expect(selection.index(in: questions) == 1)

    selection.move(by: -1, in: questions)
    selection.beginEditing(in: questions)
    questions.append(panelQuestion("さらに新着"))
    selection.endEditing()
    #expect(selection.index(in: questions) == 0)
}

private func panelQuestion(_ text: String) -> QuestionRow {
    QuestionRow(text: text, detectedAt: .now, transcriptionMS: nil, judgementMS: 0)
}
