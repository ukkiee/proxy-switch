import Foundation
import ProxySwitchApplication
import ProxySwitchCore
import ProxySwitchPresentation
import Testing

/// The import preview says which rules the list will keep below one that takes their requests first.
@Suite struct ShadowedImportWordsTests {
    func rule(_ id: String, _ names: Set<String>?, methods: Set<RuleMethod>? = nil, note: String? = nil) -> Rule {
        Rule(id: id, note: note, match: .pattern("api.example.com/graphql", stripPath: false), target: .local(port: 3000), methods: methods, graphQLOperations: names)
    }

    /// Each rule above is told with the methods it takes; the method left to the rule is not told of.
    @Test func aRuleBelowTwoIsToldOfEachWithTheMethodsItTakes() throws {
        let data = RuleExport.export([rule("cart", ["GetCart"])], headerValues: .include)
        let current = [rule("reads", nil, methods: [.GET], note: "읽기"), rule("writes", nil, methods: [.POST], note: "쓰기"),
                       rule("save", ["SaveOrder"], methods: [.GET, .POST, .PUT], note: "주문")]
        for (language, words) in [(Language.korean, ["GET 요청이 2번 규칙(읽기)에 가려짐: 4번 규칙(주문)", "POST 요청이 3번 규칙(쓰기)에 가려짐: 4번 규칙(주문)"]),
                                  (.english, ["Below Rule 2 (읽기), which takes its GET requests first: Rule 4 (주문)",
                                              "Below Rule 3 (쓰기), which takes its POST requests first: Rule 4 (주문)"])] {
            try Language.$bound.withValue(language) {
                let preview = try ImportPreview.make(data: data, current: current).get()
                #expect(preview.shadowed == words && preview.shadowedRules == 1)
            }
        }
    }

    @Test func eachIsNamedWithTheRuleAboveAsTheListWillNumberThem() throws {
        let data = RuleExport.export([rule("cart", ["GetCart"])], headerValues: .include)
        for (language, words) in [(Language.korean, "2번 규칙(api.example.com/graphql)에 가려짐: 3번 규칙(사용자)"),
                                  (.english, "Below Rule 2 (api.example.com/graphql), which takes its requests first: Rule 3 (사용자)")] {
            try Language.$bound.withValue(language) {
                let below = try ImportPreview.make(data: data, current: [rule("rest", nil), rule("user", ["GetUser"], note: "사용자")]).get()
                #expect(below.shadowed == [words])
                let above = try ImportPreview.make(data: data, current: [rule("user", ["GetUser"]), rule("rest", nil)]).get()
                #expect(above.shadowed.isEmpty)
            }
        }
    }
}
