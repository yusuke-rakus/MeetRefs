import Foundation
import Testing
@testable import MeetDocsCore

@Test func glossaryMatchesSpokenAndWrittenVariantsWithoutPartialAcronyms() {
    let matcher = TermMatcher(GlossaryTerm.builtins)
    #expect(matcher.find("今回はＣｑＲＳとEvent  Sourcingを採用します。CQRSも。") ==
            ["builtin.CQRS", "builtin.Event Sourcing"])
    #expect(matcher.find("シーキューアールエスとイベントソーシング") ==
            ["builtin.CQRS", "builtin.Event Sourcing"])
    #expect(matcher.find("Application Programming Interface、APIは？") == ["builtin.API"])
    #expect(matcher.find("PostgreSQL MySQL APIs RapidAPI API_KEY XAPI2") == [])
    #expect(matcher.find("REST APIの料金は？") == ["builtin.REST API"])
    #expect(matcher.find("REST APIのほかにAPIも") == ["builtin.REST API", "builtin.API"])
    #expect(matcher.find("SQLとdbを調べる") == ["builtin.SQL", "builtin.DB"])
}

@Test @MainActor func glossaryKeepsPreferencesButForgetsOccurrencesAcrossMeetings() async throws {
    let name = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    let glossary = Glossary(defaults: defaults)
    defer { glossary.end() }
    var personal = GlossaryTerm("MVP", "Most Valuable Player", "最優秀選手", aliases: ["エムブイピー"])
    glossary.save(personal)
    #expect(TermMatcher(glossary.terms).find("MVP") == [personal.id, "builtin.MVP"])
    glossary.begin()
    glossary.receive("MVPとエムブイピー。MVPは？")
    for _ in 0..<100 where glossary.recent.count < 2 { try await Task.sleep(for: .milliseconds(5)) }
    #expect(glossary.recent.map(\.id) == [personal.id, "builtin.MVP"])
    glossary.setHidden(personal.id, permanently: false)
    glossary.setHidden("builtin.MVP", permanently: true)
    #expect(glossary.recent.isEmpty)
    glossary.end()
    glossary.begin()
    #expect(glossary.recent.isEmpty && !glossary.mutedForMeeting(personal.id))
    personal.aliases = ["最優秀選手"]
    glossary.save(personal)
    glossary.enabled = false
    glossary.receive("SQL")
    glossary.enabled = true
    glossary.receive("最優秀選手")
    for _ in 0..<100 where glossary.recent.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
    #expect(glossary.recent == [personal])
    let reopened = Glossary(defaults: defaults)
    #expect(reopened.recent.isEmpty && reopened.hidden("builtin.MVP"))
    #expect(reopened.terms.first == personal)
    reopened.restore("builtin.MVP")
    reopened.delete(personal.id)
    let after = Glossary(defaults: defaults)
    #expect(!after.hidden("builtin.MVP") && !after.terms.contains(personal))
}
