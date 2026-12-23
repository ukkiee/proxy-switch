# Proxy Switch

[한국어](README.ko.md)

A proxy app for macOS that keeps a live website's address as it is and sends only the HTTPS requests you pick to a local dev server or another server.

Turn it on and off from the menu bar, or use the bundled command-line tool, `pxs`.

![Rule list](docs/images/panel.png)

## When to use it

- **Local development:** open `app.example.com` in the browser and see what is running on `localhost:3000`.
- **Change one path:** send only the requests for a chosen path to a staging server.
- **Add request headers:** keep the server and address, and just add headers to the request.
- **Call from another origin:** a page on `localhost` calls `api.example.com`, sent to a dev server, without CORS errors.

Only the sites in your rules go through the proxy. All other traffic is left alone.

## Install

Requires macOS 26 or later. Runs on Apple Silicon and Intel.

1. Download the `.dmg` from [Releases](https://github.com/ukkiee/proxy-switch/releases) and move Proxy Switch into the Applications folder.
2. If macOS blocks the first launch, open System Settings → Privacy & Security and click Open Anyway.
3. Approve the certificate when asked. You only do this once.

The certificate is needed to handle HTTPS requests. It is created on your Mac and never leaves it.

The app sends one request of its own: once a day it reads the latest release number from GitHub, to tell you when a new version is out. The request carries the app's name and version and nothing else. It can't be turned off. If a check fails, the app tries again an hour later, then once a day. To check right away, click "Check for Updates" at the bottom of Settings, or right-click the menu-bar icon and choose Check for Updates, which opens Settings and checks there. This also brings back a version you skipped. If GitHub has asked the app to wait, nothing is sent and the line says it couldn't check.

When a new version is out, the menu-bar icon gets a small circled up arrow in its lower right corner. To update, click the button that names the version (for example, "Update to 3.2.0") on the new-version line in the panel. After a check in Settings finds one, the button beside the version line becomes the same button. The app downloads the release, checks its signature, quits (turning the proxy off), and opens the new version. Nothing is installed until you click. If the app can't replace itself (for example, it isn't in a folder you can write to), the line offers the release page instead.

## Usage

Click the Proxy Switch icon in the menu bar, add a rule, and turn the switch on. The app is in the language picked in Settings → Language. By default it follows the Mac: Korean when Korean is the first language in your Mac's preferred languages, and English otherwise.

![Rule editor](docs/images/edit.png)

| Field | What it is | Examples |
|---|---|---|
| Pattern | The domain or path the rule applies to | `app.example.com`, `*.example.com/api` |
| Target | The server address or port to send requests to | `3000`, `localhost:3000`, `https://staging.example.com` |
| Note | A name shown above the pattern in the rule list | Local dev, Staging test |

The menu next to Pattern limits the rule to the methods you pick, such as POST or QUERY. `ANY` takes every method. On a GraphQL site, where every request goes to `/graphql`, choose "GraphQL Names…" in the same menu and enter names such as `GetUser`: the rule then takes only the requests with those names.

"Add rule" opens a menu with two starting points. "Change target server" sends matching requests to another server. "Modify request and response" keeps them going to the original server and shows Request and Response tabs right under Target, each with headers, cookies and a body to change. Either one saves the same kind of rule: a rule that goes to another server can change requests and responses too, from the "Modify request and response" row on its screen.

![Modify request and response](docs/images/rewrite.png)

Pick GraphQL as the request body's format to edit its query and variables separately.

![GraphQL request body](docs/images/graphql.png)

Under Advanced, "Allow CORS" adds CORS headers to responses so the browser doesn't block requests from pages on another origin. It allows only requests from localhost and from sites whose rules go through the proxy. Turn on "Disable caching" when your changes don't show up. It can't clear files the browser saved before you turned it on, so hard-reload once. On a rule set to "Original", disabling caching isn't available, and "Allow CORS" is offered only with a rule response, so the live server's signed-in data is never opened to other origins.

Rules that send to another server point redirects aimed at the target back to your site, and fix cookies the browser would otherwise drop. A cookie set this way stays on the site after you turn the rule off, and can replace the live site's cookie of the same name. To leave addresses as the target sent them, add `--keep-addresses` with `pxs`.

When you add a rule, the ports your dev servers are listening on show up under Target. Click one to fill it in.

The clock button at the bottom of the panel opens Recent requests. Each row shows the request's result, where it was sent, and the rule that took it, and the list updates on its own while the screen is open. Search, filter, and sort the list, and open a row to add a rule for its address or edit the rule that took it.

![Recent requests](docs/images/log.png)

To use your rules from a phone on the same Wi-Fi, open Phone connection in Settings and turn it on. It works only while Proxy Switch is on. Open the QR code with the phone's camera and follow the page that opens: it walks you through installing and trusting the certificate and setting the Wi-Fi proxy to Automatic. Its Progress turns to "All set" once the phone's requests to your rules go through the Mac, and if https fails on the phone, the page shows what to check on that kind of phone. Turn it on only on a network you trust: anyone on the same network could pose as a connected phone. When you're done, set the phone's Wi-Fi proxy back to Off and remove the certificate profile.

![Phone setup page](docs/images/phone.png)

## Command-line tool

`pxs` adds rules and turns the proxy on and off from the terminal.

```sh
pxs map app.example.com 3000  # add a rule that sends to the local server
pxs on                        # turn on
pxs status                    # show status
pxs off                       # turn off
```

`pxs map` and `pxs rules set` take `--cors` and `--cache-off` for the same two options, and `--response-header K=V` (repeat it for more) to add or replace a response header. In the panel, response headers are set on the Response tab of "Modify request and response", and they work on "Original" rules too.

They also take `--delay MS` (up to 60000) to wait before asking the target, and `--status CODE` to answer with that status and an empty body without asking the target. Use them to try out a slow or failing server. Both work on "Original" rules too: with `--status` the live server is never contacted, and `--cors` is accepted there only together with `--status`.

In the panel, open the Response tab of "Modify request and response". Set "Source" to "This rule" to answer without asking the server, then enter the status code and, under Body, choose "Write" to send one. "Delay" (milliseconds, blank for none) works with either choice. A page on another origin can read a rule response only with "Allow CORS" on, under Advanced.

**Before going back to 3.11.0 or older:** delete any "Original" rule that has a delay or a rule response. Those versions may treat a settings file holding one as broken, move it aside and start with no rules.

To answer with a body too, add `--response-body TEXT` or `--response-body-file PATH` (UTF-8, up to 64 KB). A JSON object or array goes out as `application/json` and anything else as plain text, unless you set `--response-header Content-Type=…`. `pxs rules set --no-response-body` removes the body, and `--no-status` removes both. On an "Original" rule with CORS on, use `--no-status --no-cors`. The bodies of all your rules can add up to 256 KB.

To apply a rule to some methods only, add `--method` (repeat it or join with commas). Requests with other methods go on to the next rule, so one path can have a rule for reads and another for writes. A browser's CORS preflight follows the rule of the method it asks about. Two rules on the same pattern must not share a method, unless GraphQL names tell them apart (below). `pxs rules set --no-method` applies the rule to every method again.

```sh
pxs map app.example.com/api 3000 --method GET,HEAD           # reads go to the dev server
pxs map app.example.com/api 3000 --method POST --status 500  # saves fail
```

To pick out GraphQL requests, add `--graphql` with an operation name (repeat it or join with commas; case counts). The name is read from `operationName` in the body, or from `query` when it holds just one named operation; for GET and HEAD, from the same two parameters in the address. Requests with other names go on to the next rule. Rules on the same pattern may share a method when they have no name in common, or when only one of them has names. A new rule with names goes right above a rule on the same pattern without any. `pxs import --replace` keeps the file's order instead, and an import tells you which rules with names end up below a rule that takes their requests first. `pxs rules set --no-graphql` removes the condition.

```sh
pxs map api.example.com/graphql passthrough --graphql GetUser --replace-response-body '{"data":{"user":null}}'  # change GetUser's response only
pxs map api.example.com/graphql 3000 --graphql SaveOrder --status 500                                          # only the SaveOrder mutation fails
```

**Careful:**

- A batch (an array), a file upload and a persisted query sent as a hash without `operationName` have no name to read, so they go on to the next rule or the real server.
- When a rule with names could take the request, a body over 1 MB that is a JSON object, or blank for the whole first 1 MB, can't be read for one, and neither can a compressed body. It is answered with an error page and not sent. Other large bodies, such as an array or a file, have no name and go on. GET and HEAD bodies are not looked at.
- A CORS preflight has no name, so rules with names never take it.
- Proxy Switch 3.9.0 and earlier don't know this condition. If one reads your rules file, the rule applies to every request to that address.

QUERY is one of the methods: a read that carries its question in the body, like a search. In `fetch`, write `method: "QUERY"` in capitals. fetch capitalizes only DELETE, GET, HEAD, OPTIONS, POST and PUT, so `"query"` goes out lowercase and the proxy refuses it with a 400 before looking at any rule.

Rules can also change parts of a request or response, on "Original" rules too. Repeat any of the six header and cookie options for more; each body takes one text or one file per direction.

- `--drop-header NAME` and `--drop-response-header NAME` remove a header.
- `--cookie NAME=VALUE` sets a cookie on the request only, and `--drop-cookie NAME` takes one out. The browser keeps neither change.
- `--response-cookie 'NAME=VALUE; Path=/'` adds a Set-Cookie line, replacing the server's line for that name. `--drop-response-cookie NAME` removes the server's.
- `--replace-request-body TEXT` (or `--replace-request-body-file PATH`) sends that text in place of the page's body, on POST, PUT, PATCH and QUERY requests only.
- `--replace-response-body TEXT` (or `--replace-response-body-file PATH`) gives the browser that text in place of the server's body.

`--replace-response-body` still asks the server and keeps the status it answers with; only the body changes. `--status` with `--response-body` never asks the server. The two can't go on one rule. A 204, 205 or 304 answer has no body to replace, so only the body replacement is skipped: the rule's header and cookie changes, and the caching rules that follow from them, still apply, and Recent requests says why the body stayed. A rule that replaces a body can't also set a header the replacement removes, such as Content-Encoding, Expect or Range; Content-Type is fine.

**Careful:** a replaced request body goes to the real server as you, signed in. Whatever the page meant to send, the server gets and saves your text, so on an "Original" rule narrow it with `--method`. A response cookie stays on the site after you turn the rule off and can replace the live site's cookie of the same name, which may sign you out. `pxs` warns about it when you add one, and so does the panel.

```sh
pxs map account.example.com/api/me passthrough --replace-response-body '{"plan":"expired"}'  # see the expired-plan screen
pxs map app.example.com passthrough --response-cookie 'beta=1; Path=/'                         # turn a feature flag on
```

The panel edits all of these under "Modify request and response": a header is set or removed, a cookie set or removed (a response cookie's value takes its attributes, such as `on; Path=/; Max-Age=3600`), and a body is kept or replaced whole, saved exactly as typed. Pick the body's format (JSON, Text, HTML, XML, JavaScript, and GraphQL and x-www-form-urlencoded for requests) and the Content-Type header follows; "Auto" sends it as JSON or plain text by what is in it. A GraphQL body is edited as a query and its variables. Every request whose body the rule replaces (POST, PUT, PATCH or QUERY) goes out with that query, whatever operation it had, so narrow the rule with GraphQL names if it should take only some. JSON can be formatted, and a broken line is marked without stopping the save. Brackets, quotes and tags close themselves as you type, and new lines are indented. The Content-Type you pick for a request goes on every method the rule matches, so narrow the methods if the rule also catches a DELETE with a body. `pxs rules set` removes each with its `--no-` option, such as `--no-cookies` or `--no-replace-request-body`. A group is set under "Advanced" on the add and edit screens. Kept addresses and a name are set only with `pxs`.

```sh
pxs ports                                   # ports your dev servers are listening on
pxs map app.example.com 3000 --group local  # add a rule to the "local" group
pxs group use local                         # turn that group's rules on, other groups' off
pxs phone on                                # open the phone connection
pxs log clear                               # clear the recent requests
pxs test https://app.example.com/api/users  # which rule takes this request, and where it goes
```

`pxs group use` leaves rules in no group alone. Once you have groups the panel shows a group menu at the bottom; unlike `use`, picking a group there turns only that group on or off. When rules for one address are on in two groups, the one higher in the list takes the request. `pxs phone on` works only while the proxy is on, and a phone still joins by opening the QR code on the Mac's screen.

`pxs test` sends nothing: it judges the address the way the proxy would, with routing on or off, and also names rules that match but are off, take other methods or GraphQL names, or sit below the one that takes it. It exits 0 when a rule takes the request and 53 when none does. When the answer depends on the GraphQL name it says so and exits 54; give the name with `--graphql NAME`. Settings in the panel has the same test.

`pxs on --config FILE` turns on rules a project shares in a file, and asks first for what they could do as you. A file whose rules send to another server needs `--allow-remote`; set or remove headers, set or remove request cookies, or remove response cookies `--allow-headers`; set or replace a response body `--allow-body`; replace a request body `--allow-request-body`; and add response cookies `--allow-response-cookies`. Without them it exits 47 and names the flags it needs.

Run `pxs --help` for every command and option. All commands accept `--json`, which makes them easy to script or hand to an AI agent.

## Build from source

```sh
swift test          # run the tests
scripts/bundle.sh   # build the app
```

The build produces `dist/Proxy Switch.app`.
