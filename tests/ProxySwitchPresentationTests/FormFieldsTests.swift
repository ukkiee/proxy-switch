import ProxySwitchPresentation
import Testing

/// An x-www-form-urlencoded body as rows: the text is what is kept, and the
/// rows are that text read.
@Suite struct FormFieldsTests {
    func body(_ text: String) -> RewriteBody { RewriteBody(replaces: true, text: text) }
    func pairs(_ body: RewriteBody) -> [String] { body.fields.map { $0.name + "|" + $0.value } }

    @Test func theTextIsReadByTheURLStandard() {
        #expect(pairs(body("a=1&b=x+y%20z&&a=2&flag&=v&k=a=b&%ED%95%9C=%EA%B8%80&p=%2B%26%3D%25&bad=%zz%4")) == [
            "a|1", "b|x y z", "a|2", "flag|", "|v", "k|a=b", "한|글", "p|+&=%", "bad|%zz%4"])
        #expect(body("").fields.isEmpty)
    }

    /// Looking and adding a blank row write nothing, however the text is spelled.
    @Test(arguments: ["a=1&&b=2&", "x=%7e%20+", "a=%zz&%FF=%ff", "", "flag", "="])
    func untouchedTextStaysByteForByte(_ text: String) {
        var body = body(text)
        _ = body.fields
        let added = body.addField()
        #expect(body.text == text)
        #expect(body.addField() == added, "a second blank row")
        body.removeField(added)
        #expect(body.text == text)
    }

    /// What is typed goes out encoded and reads back as typed.
    @Test(arguments: ["홍 길동", "a+b", "a&b=c", "100%", "줄\n바꿈", "~!*()'-._", "😀", "\u{1112}\u{1161}"])
    func typedValuesRoundTrip(_ typed: String) throws {
        var body = body("a=1")
        let id = body.addField()
        var field = try #require(body.fields.first { $0.id == id })
        field.name = typed
        field.value = typed
        body.update(field)
        let read = RewriteBody(replaces: true, text: body.text).fields
        #expect(read.count == 2 && read[1].name.sameBytes(as: typed) && read[1].value.sameBytes(as: typed))
        #expect(body.text.utf8.allSatisfy { $0 < 0x80 && $0 != 0x20 && $0 != 0x0A })
    }

    @Test func theStandardsEncodingIsUsed() throws {
        var body = body("")
        let id = body.addField()
        var field = try #require(body.fields.first { $0.id == id })
        field.name = "한 a"
        field.value = "+&=~*"
        body.update(field)
        #expect(body.text == "%ED%95%9C+a=%2B%26%3D%7E*")
    }

    /// An edit rewrites its own part only: the others keep their spelling, order and repeats.
    @Test func anEditLeavesTheOtherFieldsAsSpelled() {
        var body = body("t=a%20b&t=%7e&flag&bad=%FF")
        var fields = body.fields
        fields[1].value = "x y"
        body.update(fields[1])
        #expect(body.text == "t=a%20b&t=x+y&flag&bad=%FF")
        // Its name alone: the value it cannot spell in UTF-8 stays as it was.
        fields = body.fields
        fields[3].name = "good"
        body.update(fields[3])
        #expect(body.text == "t=a%20b&t=x+y&flag&good=%FF")
        body.removeField(fields[0].id)
        #expect(body.text == "t=x+y&flag&good=%FF")
        // A name's own spelling stays while its value, or another row, is edited.
        var spelled = self.body("a%20b=1&%7e=2")
        fields = spelled.fields
        fields[0].value = "3"
        spelled.update(fields[0])
        #expect(spelled.text == "a%20b=3&%7e=2")
        // A row that is gone writes nothing when its field says goodbye.
        body.update(fields[0])
        #expect(body.text == "t=x+y&flag&good=%FF")
    }

    /// The text changed elsewhere (the enlarged editor) is what the rows show next.
    @Test func theRowsFollowTheText() {
        var body = body("a=1")
        _ = body.addField()
        body.text = "b=2"
        #expect(pairs(body) == ["b|2"])
    }
}
