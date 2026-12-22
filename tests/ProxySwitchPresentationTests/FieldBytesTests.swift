import ProxySwitchCore
import ProxySwitchPresentation
import Testing

/// Rows over a form body: bytes decide what is a field and what was edited,
/// and all the text no row was edited in stays as it is.
@Suite struct FieldBytesTests {
    func body(_ text: String) -> RewriteBody { RewriteBody(replaces: true, text: text) }

    /// "&" and a mark after it are one Character, and still two bytes the server splits at.
    @Test func aSeparatorBeforeACombiningMarkStillSeparates() {
        #expect(body("a=1&\u{301}b=2").fields.map(\.value) == ["1", "2"])
        #expect(body("a=\u{301}1").fields.map(\.name) == ["a"])
    }

    @Test func anEditLeavesTheGapsAlone() {
        var body = body("&a=1&&&b=2&")
        var fields = body.fields
        fields[1].value = "3"
        body.update(fields[1])
        #expect(body.text == "&a=1&&&b=3&")
        // One "&" beside it goes with a row; the gaps stay.
        body.removeField(fields[0].id)
        #expect(body.text == "&&&b=3&")
        body.removeField(fields[1].id)
        #expect(body.text == "&&&")
    }

    @Test func removingTheOnlyRowLeavesNoText() {
        var body = body("a=1")
        body.removeField(body.fields[0].id)
        #expect(body.text.isEmpty && body.fields.isEmpty)
    }

    /// A deleted row's field may still report what was typed in it.
    @Test func anIDIsNeverGivenAgain() {
        var body = body("a=1&b=2")
        let gone = body.fields[1]
        body.removeField(gone.id)
        let added = body.addField()
        #expect(added != gone.id)
        var late = gone
        late.value = "late"
        body.update(late)
        #expect(body.text == "a=1")
        // Nor by a text read anew.
        let old = body.fields[0]
        body.text = "z=9"
        var stale = old
        stale.value = "late"
        body.update(stale)
        #expect(body.text == "z=9")
    }

    /// The same syllable in other bytes is another body, not the same form.
    @Test func aBodyRetypedInOtherBytesIsAChange() {
        var form = RuleForm.rewriting()
        form.request.body = RewriteBody(replaces: true, text: "\u{AC00}")
        var changed = form
        changed.request.body.text = "\u{1100}\u{1161}"
        #expect(changed != form)
    }

    // MARK: The Content-Type row set aside

    func headers(_ form: RuleForm) -> [String] { form.request.headers.map { $0.name + ":" + $0.value } }

    func form(_ rows: [RewriteRow]) -> RuleForm {
        var form = RuleForm.rewriting()
        form.pattern = "app.example.com"
        form.request.body = RewriteBody(replaces: true, text: "a")
        form.request.headers = rows
        return form
    }

    /// Rows above it went, or were added below, while it was away.
    @Test func theSetAsideRowComesBackBetweenItsNeighbours() {
        var form = form([RewriteRow(name: "A"), RewriteRow(name: "B"), RewriteRow(name: "Content-Type", value: "application/json"), RewriteRow(name: "C")])
        form.setReplacesBody(false, .request)
        form.request.headers.removeFirst()
        form.setReplacesBody(true, .request)
        #expect(headers(form) == ["B:", "Content-Type:application/json", "C:"])
    }

    /// Another Content-Type row that was there all along does not make it go:
    /// looking at "keep" changes nothing, and the save says what clashes.
    @Test(arguments: [RewriteAction.set, .drop])
    func aRowThatWasThereAllAlongDoesNotDropIt(_ action: RewriteAction) {
        var form = form([RewriteRow(name: "content-type", action: action, value: "application/xml"), RewriteRow(name: "Content-Type", value: "application/json")])
        let before = headers(form)
        form.setReplacesBody(false, .request)
        form.setReplacesBody(true, .request)
        #expect(headers(form) == before)
        guard case .failure(let errors) = RuleFormCheck.check(form, id: "r", source: .app, others: []) else {
            Issue.record("saved with two")
            return
        }
        #expect(!errors.of(.headers).isEmpty)
    }
}
