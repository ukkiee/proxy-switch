import Foundation
import ProxySwitchCore

/// A whole HTML answer: the document and the headers that must travel with it.
struct Page {
    let html: String
    /// Besides Content-Type, Content-Length and Cache-Control, which every
    /// engine answer carries.
    let headers: [(String, String)]
}

/// The one frame every engine page is drawn in: document head, the shared
/// style, the card, and the policy headers. Screens give only their content.
enum PageFrame {
    enum Kind {
        /// No script at all. Error pages are drawn in the origin of the site
        /// that was intercepted, where a script would reach its cookies and
        /// storage; the phone's notices have nothing to run.
        case noScript
        /// The phone's setup page, on the listener's own origin: one inline
        /// script, let in by its nonce, that may call back to that origin.
        case script(HTML, nonce: String)
    }

    static func page(title: String, kind: Kind, body: HTML) -> Page {
        let script: HTML
        let policy: String
        switch kind {
        case .noScript:
            script = .empty
            policy = noScriptPolicy
        case .script(let code, let nonce):
            script = "<script nonce=\"\(nonce)\">\(code)</script>"
            policy = "default-src 'none'; style-src 'unsafe-inline'; script-src 'nonce-\(nonce)'; connect-src 'self'; base-uri 'none'; form-action 'none'"
        }
        let document: HTML = """
        <!doctype html>
        <html lang="\(Language.current.rawValue)"><head><meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <meta name="color-scheme" content="light dark">
        <title>\(title)</title>
        <style>\(style)</style>
        </head><body><main><div class="card">
        \(body)
        </div></main>\(script)</body></html>

        """
        return Page(html: document.rendered, headers: [
            ("Content-Security-Policy", policy),
            ("X-Content-Type-Options", "nosniff"),
            ("Referrer-Policy", "no-referrer"),
        ])
    }

    static let noScriptPolicy = "default-src 'none'; style-src 'unsafe-inline'; base-uri 'none'; form-action 'none'"

    /// A fresh value for one answer's script nonce.
    static func nonce() -> String {
        var generator = SystemRandomNumberGenerator()
        return (0..<16).map { _ in String(format: "%02x", UInt8.random(in: 0...255, using: &generator)) }.joined()
    }

    static var style: HTML {
        let light = PagePalette.light
        let dark = PagePalette.dark
        return """
        :root{color-scheme:light dark;\(light.variables)}\
        @media (prefers-color-scheme:dark){:root{\(dark.variables)}}\
        html{font-size:100%}\
        @supports (font:-apple-system-body){html{font:-apple-system-body}}\
        body{margin:0;background:var(--page);color:var(--text);font-family:system-ui,-apple-system,"Segoe UI",Roboto,sans-serif;line-height:1.5;overflow-wrap:anywhere}\
        :lang(ko){word-break:keep-all}\
        main{box-sizing:border-box;max-width:36rem;margin:0 auto;padding:\(SurfaceLook.padding)px}\
        .card{background:var(--card);border-radius:\(SurfaceLook.cornerRadius)px;padding:\(SurfaceLook.padding + 4)px \(SurfaceLook.padding)px}\
        .card>:last-child{margin-bottom:0}\
        h1{font-size:1.375rem;line-height:1.3;margin:0 0 .5rem}\
        h2{font-size:1.0625rem;line-height:1.3;margin:1.5rem 0 .5rem}\
        h3{font-size:1rem;margin:1rem 0 .25rem}\
        p{margin:.5rem 0}ol,ul{margin:.5rem 0;padding-left:1.25rem}li{margin:.25rem 0}\
        a{color:var(--link)}code{font-family:ui-monospace,Menlo,monospace;font-size:.9375em}\
        .muted,.eyebrow{color:var(--muted)}.eyebrow{font-size:.875rem;font-weight:600;margin:0 0 .25rem}.small{font-size:.875rem}\
        .sender{display:flex;gap:.5rem;align-items:baseline;background:var(--inner);color:var(--muted);border-radius:\(SurfaceLook.innerCornerRadius)px;padding:12px;font-size:.9375rem;margin:1rem 0}\
        .sender::before{content:"";flex:none;width:.5rem;height:.5rem;border-radius:50%;background:var(--brand);transform:translateY(-.1rem)}\
        .button{display:inline-block;box-sizing:border-box;min-height:44px;padding:.625rem 1.125rem;border:0;border-radius:\(SurfaceLook.innerCornerRadius)px;background:var(--brand);color:var(--on-brand);font:inherit;font-weight:600;line-height:1.5;text-decoration:none;cursor:pointer}\
        .button.quiet{background:var(--inner);color:var(--text);box-shadow:inset 0 0 0 1px var(--line)}\
        .actions{margin-top:1.25rem}\
        details{background:var(--inner);border-radius:\(SurfaceLook.innerCornerRadius)px;padding:0 12px;margin:.75rem 0}\
        details[open]{padding-bottom:12px}summary{font-weight:600;padding:12px 0;cursor:pointer}\
        .copy{display:flex;flex-wrap:wrap;gap:8px;align-items:stretch;margin:.5rem 0}\
        .address{flex:1 1 12rem;min-width:0;box-sizing:border-box;min-height:44px;padding:.625rem;border:1px solid var(--line);border-radius:\(SurfaceLook.innerCornerRadius)px;background:var(--card);color:var(--text);font-size:1rem;line-height:1.4;overflow-wrap:anywhere;-webkit-user-select:all;user-select:all}\
        .checks{list-style:none;padding:0}.checks li{display:flex;gap:.5rem}\
        .checks .mark{flex:none;width:1.25rem;text-align:center;font-weight:700}\
        .checks .done .mark::before{content:"\u{2713}";color:var(--ok)}.checks .todo .mark::before{content:"\u{25CB}";color:var(--muted)}\
        .checks .warn .mark::before{content:"!";color:var(--warn)}\
        .checks .done .no,.checks .done .fix,.checks .todo .yes,.checks .todo .fix,.checks .warn .yes,.checks .warn .no{display:none}.checks .todo{color:var(--muted)}\
        .alert{color:var(--warn);font-weight:600}\
        .trouble{background:var(--inner);border-radius:\(SurfaceLook.innerCornerRadius)px;padding:4px 12px 12px;margin:.75rem 0}\
        .trouble .alert{margin-top:.5rem}\
        .finished{margin:.75rem 0}\
        .finished .status{display:flex;gap:.5rem;align-items:center;margin:0;color:var(--ok)}\
        .finished .status::before{content:"\u{2713}";flex:none;width:1.25rem;height:1.25rem;border-radius:50%;background:var(--ok);color:var(--card);font-size:.8125rem;font-weight:700;line-height:1.25rem;text-align:center}\
        .finished .status+p{margin:.25rem 0 0 1.75rem}\
        [hidden]{display:none!important}
        """
    }
}

/// The page colours for one theme. The brand and surface come from
/// `SurfaceLook`; text colours follow the system's label colours, and each
/// text colour reaches 4.5:1 on every surface it is drawn on (a test checks).
struct PagePalette {
    let page: SRGB
    let card: SRGB
    let inner: SRGB
    let text: SRGB
    let muted: SRGB
    let line: SRGB
    let brand: SRGB
    let onBrand: SRGB
    let link: SRGB
    let warn: SRGB
    let ok: SRGB

    static let light = PagePalette(
        page: SRGB(hex: 0xE8E8EB), card: SRGB(white: SurfaceLook.surfaceWhiteLight), inner: SRGB(hex: 0xFFFFFF),
        text: SRGB(hex: 0x1D1D1F), muted: SRGB(hex: 0x6E6E73), line: SRGB(hex: 0xC7C7CC),
        brand: SurfaceLook.brandOnLight, onBrand: SRGB(hex: 0xFFFFFF), link: SurfaceLook.brandOnLight,
        warn: SRGB(hex: 0xB45309), ok: SRGB(hex: 0x1E7B34))

    /// The brand colour itself reads under 4.5:1 as small text on the dark
    /// card, so links take it lightened; buttons keep it with dark text.
    static let dark = PagePalette(
        page: SRGB(hex: 0x0E0E10), card: SRGB(white: SurfaceLook.surfaceWhiteDark), inner: SRGB(hex: 0x2C2C2E),
        text: SRGB(hex: 0xEEEEEE), muted: SRGB(hex: 0xA1A1A6), line: SRGB(hex: 0x48484A),
        brand: SurfaceLook.brandOnDark, onBrand: SRGB(hex: 0x1C1C1E), link: SurfaceLook.brandOnDark.mixed(with: SRGB(white: 1), 0.35),
        warn: SRGB(hex: 0xFF9F0A), ok: SRGB(hex: 0x32D74B))

    /// Every (text, background) pair the style draws.
    var textPairs: [(name: String, text: SRGB, background: SRGB)] {
        var pairs: [(String, SRGB, SRGB)] = [("on-brand on brand", onBrand, brand)]
        for (surface, colour) in [("card", card), ("inner", inner)] {
            for (name, foreground) in [("text", text), ("muted", muted), ("link", link), ("warn", warn), ("ok", ok)] {
                pairs.append(("\(name) on \(surface)", foreground, colour))
            }
        }
        return pairs
    }

    var variables: String {
        [("page", page), ("card", card), ("inner", inner), ("text", text), ("muted", muted), ("line", line),
         ("brand", brand), ("on-brand", onBrand), ("link", link), ("warn", warn), ("ok", ok)]
            .map { "--\($0.0):\($0.1.hex)" }.joined(separator: ";")
    }
}
