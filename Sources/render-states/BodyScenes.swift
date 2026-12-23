import ProxySwitchApplication
import ProxySwitchCore
import ProxySwitchPresentation
import ProxySwitchUI
import SwiftUI

/// The body editor's pictures: a format each, what is wrong with a text, a
/// long one, the screen of its own, and forms that were refused.
@MainActor
func bodyCases() -> [RenderCase] {
    /// The add screen with the editor under the target, on `side`'s tab.
    func adding(_ side: MessageSide, _ text: String, _ format: BodyFormat?, _ more: @escaping (PanelStore) -> Void = { _ in }) -> AnyView {
        panel(Fake.status(.off)) { store in
            store.openAddRewrite()
            store.form.pattern = "account.example.com/api/me"
            store.form.rewriteTab = side
            store.setReplacesBody(true, side)
            if side == .request { store.form.request.body.text = text } else { store.form.response.body.text = text }
            if let format { store.chooseBodyFormat(format, side) }
            more(store)
        }
    }
    let json = """
        {
          "name": "Test User",
          "plan": "pro",
          "seats": 12,
          "trial": false,
          "tags": ["beta", null]
        }
        """
    let broken = """
        {
          "name": "Test User",
          "plan": "pro"
          "seats": 12
        }
        """
    let long = "[\n" + (1...120).map { #"  {"id": \#($0), "name": "Item \#($0)", "price": \#($0).50, "active": \#($0 % 2 == 0)}"# }.joined(separator: ",\n") + "\n]"
    let html = """
        <!doctype html>
        <!-- maintenance page -->
        <html lang="ko">
          <body class="notice">
            <h1>Back soon &amp; better</h1>
            <script>const wait = 5 * 60; // seconds</script>
          </body>
        </html>
        """
    let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <plan id="pro">
          <seats>12</seats>
          <note><![CDATA[a < b]]></note>
        </plan>
        """
    let script = """
        // Feature flags the page reads
        export const flags = {
          newPlan: true,
          limit: 12,
          match: /^pro-\\d+$/i,
        };
        window.flags = flags;
        """
    let form = "name=%ED%99%8D+%EA%B8%B8%EB%8F%99&plan=pro&tag=a%26b&tag=c%3Dd&redirect_uri_after_sign_in=https%3A%2F%2Fapp.example.com%2F"
    let query = """
        # The account page
        query GetUser($id: ID!, $first: Int = 10) {
          user(id: $id) @live {
            name
            ...OnPro
            orders(first: $first, note: "beta") { id }
          }
        }
        """
    let variables = """
        {
          "id": "u-1024",
          "first": 20
        }
        """
    let short = "query GetUser($id: ID!) {\n  user(id: $id) { name }\n}"
    /// A GraphQL body with these typed into its two areas.
    func graphQL(_ query: String, _ variables: String, from text: String = "", _ more: @escaping (PanelStore) -> Void = { _ in }) -> AnyView {
        adding(.request, text, .graphQL) { store in
            store.form.request.body.typedQuery = query
            store.form.request.body.typedVariables = variables
            more(store)
        }
    }
    return [
        // JSON with no Content-Type row: the menu says automatic, and as what it goes out.
        RenderCase(name: "20a-body-automatic", height: .underCap) { adding(.response, json, nil) },
        // A type chosen: its header row is there above.
        RenderCase(name: "20b-body-json", height: .underCap) { adding(.request, json, .json) },
        RenderCase(name: "20c-body-text", height: .underCap) {
            adding(.response, Language.current.text("점검 중이에요.\n잠시 뒤에 다시 와 주세요.", "Down for maintenance.\nPlease come back soon."), .text)
        },
        RenderCase(name: "20d-body-html", height: .underCap) { adding(.response, html, .html) },
        RenderCase(name: "20e-body-xml", height: .underCap) { adding(.response, xml, .xml) },
        RenderCase(name: "20f-body-javascript", height: .underCap) { adding(.response, script, .javaScript) },
        // A form's fields: Korean, "&" and "=" as they are meant, a name twice, a name the column cuts.
        RenderCase(name: "20g-body-form-fields", height: .atCap) { adding(.request, form, .form) },
        // A type the menu does not know shows as written.
        RenderCase(name: "20h-body-other-type", height: .underCap) {
            adding(.response, "a: 1\nb: 2", nil) { store in
                store.form.response.headers = [RewriteRow(name: "Content-Type", value: "application/x-yaml; charset=utf-8")]
            }
        },
        // The line is marked, and the words say how it goes out all the same.
        RenderCase(name: "20i-body-json-error", height: .underCap) { adding(.response, broken, nil) },
        RenderCase(name: "20j-body-json-error-chosen", height: .underCap) { adding(.response, #"{"name": "Test User", "tags": ["beta""#, .json) },
        // Past its tallest the area scrolls inside, and long lines wrap under one number.
        RenderCase(name: "20k-body-long", height: .atCap) { adding(.response, long, nil) },
        // Rows without a value field: the name takes the room. This many rows
        // under the answer's own fill the panel, and the form scrolls.
        RenderCase(name: "20l-rows-without-values", height: .atCap) {
            adding(.response, json, .json) { store in
                store.form.response.headers += [RewriteRow(name: "Content-Security-Policy-Report-Only", action: .drop),
                                                RewriteRow(name: "Strict-Transport-Security", value: "max-age=0")]
                store.form.response.cookies = [RewriteRow(name: "__Secure-next-auth.session-token", action: .drop)]
            }
        },
        // The tallest form with the editor under the target: rows on every section and a long body.
        RenderCase(name: "20m-body-tallest-form", height: .atCap) {
            adding(.request, long, .json) { store in
                store.form.methods = [.POST]
                store.form.request.headers += [RewriteRow(name: "X-Debug", value: "1"), RewriteRow(name: "X-Request-Id", action: .drop)]
                store.form.request.cookies = [RewriteRow(name: "beta", value: "1"), RewriteRow(name: "tracking", action: .drop)]
            }
        },
        // The body on its own screen fills the panel, whatever its length.
        RenderCase(name: "20n-body-enlarged", height: .atCap) { adding(.response, long, .json) { $0.openBodyEditor() } },
        RenderCase(name: "20o-body-enlarged-json-error", height: .atCap) { adding(.response, broken, .json) { $0.openBodyEditor() } },
        // A form's body there is its text.
        RenderCase(name: "20p-body-enlarged-form", height: .atCap) { adding(.request, form, .form) { $0.openBodyEditor() } },
        // The engine calls it JSON and browsers do not: the comma's line, and both of those.
        RenderCase(name: "20q-body-json-trailing-comma", height: .underCap) {
            adding(.response, "{\n  \"name\": \"Test User\",\n  \"tags\": [\"beta\", null],\n}", nil)
        },
        // Sound JSON the engine still sends as text: no line is marked.
        RenderCase(name: "20r-body-json-sent-as-text", height: .underCap) { adding(.response, "{\n  \"limit\": 1e400\n}", nil) },
        // More fields than rows are made for: the text, and why.
        RenderCase(name: "20s-body-form-many-fields", height: .atCap) {
            adding(.request, (1...200).map { "item_\($0)=\($0)" }.joined(separator: "&"), .form)
        },
        // A type of the person's own, cut in the menu and in the warning.
        RenderCase(name: "20t-body-long-type", height: .underCap) {
            adding(.response, broken, nil) { store in
                store.form.response.headers = [RewriteRow(name: "Content-Type", value: "application/" + String(repeating: "vnd.example.account.", count: 40) + "v2+json; charset=utf-8")]
            }
        },
        // A query and its variables, an area each, and what a rule without names does.
        RenderCase(name: "20u-body-graphql-empty", height: .atCap) { adding(.request, "", .graphQL) },
        RenderCase(name: "20v-body-graphql", height: .atCap) { graphQL(query, variables) },
        // The line is the variables' own, and operationName is one the query lacks.
        RenderCase(name: "20w-body-graphql-errors", height: .atCap) {
            graphQL(short, "{\n  \"id\": \"u-1024\"\n  \"first\": 20\n}", from: #"{"operationName":"GetAccount","query":""}"#)
        },
        // JSON, and no object.
        RenderCase(name: "20x-body-graphql-variables-no-object", height: .atCap) { graphQL(short, #"["u-1024", 20]"#) { $0.openBodyEditor() } },
        RenderCase(name: "20y-body-graphql-enlarged", height: .atCap) { graphQL(query, variables) { $0.openBodyEditor() } },
        RenderCase(name: "20z-body-graphql-tallest-form", height: .atCap) {
            graphQL((1...40).map { "query Q\($0) { user(id: \($0)) { name } }" }.joined(separator: "\n"), long, from: #"{"operationName":"GetAccount","query":""}"#) { store in
                store.form.methods = [.POST]
                store.form.request.headers += [RewriteRow(name: "X-Debug", value: "1"), RewriteRow(name: "X-Request-Id", action: .drop)]
                store.form.request.cookies = [RewriteRow(name: "beta", value: "1"), RewriteRow(name: "tracking", action: .drop)]
            }
        },
        // GraphQL chosen for a text it cannot be read from: the text and its format stay.
        RenderCase(name: "21a-body-graphql-refused", height: .underCap) { adding(.request, "name=Test User", .text) { $0.chooseBodyFormat(.graphQL, .request) } },
        RenderCase(name: "21b-body-graphql-enlarged-errors", height: .atCap) {
            graphQL(query, "{\n  \"id\": \"u-1024\",\n}", from: #"{"operationName":"GetAccount","query":""}"#) { $0.openBodyEditor() }
        },
        // Variables that end before their text does, and a name of many lines.
        RenderCase(name: "21c-body-graphql-enlarged-keys", height: .atCap) {
            graphQL(query, "{\n  \"id\": \"u-1024\"\n}, \"extensions\": {}", from: "{\"operationName\":\"Get\(String(repeating: #"\n"#, count: 38))Account\",\"query\":\"\"}") { $0.openBodyEditor() }
        },
        // pxs changed the note and the target while the form had its own: nothing is saved until asked again.
        RenderCase(name: "09v-edit-rule-changed", height: .underCap) {
            panel(Fake.status(.on)) { store in
                store.openEdit("r-1")
                store.form.note = "checkout"
                store.form.target = "4100"
                guard case .success(let save) = store.checkForm(newID: { "new" }), let opened = store.editingRule else { return }
                var now = opened
                (now.note, now.target) = ("payments", .local(port: 5000))
                store.show(FormRefusal(save: save, error: ControlError(.ruleConflict, "the rule changed after the edit was opened",
                                                                       staleEdit: StaleEdit(opened: opened, now: now))))
            }
        },
        // A save refused while settings were open: the main screen offers what was typed.
        RenderCase(name: "04s-on-kept-form", height: .underCap) {
            panel(Fake.status(.on)) { store in
                store.openEdit("r-1")
                store.form.pattern = "shop.example.com/checkout/payment/confirmation"
                guard case .success(let save) = store.checkForm(newID: { "new" }) else { return }
                let handed = store.handOverForm()
                store.openSettings()
                store.saveRefused(save, ControlError(.ruleConflict, "another rule has this name"), handed: handed)
                store.back()
            }
        },
    ]
}
