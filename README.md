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

## Usage

Click the Proxy Switch icon in the menu bar, add a rule, and turn the switch on. The app is in the language picked in Settings → Language. By default it follows the Mac: Korean when Korean is the first language in your Mac's preferred languages, and English otherwise.

![Rule editor](docs/images/edit.png)

| Field | What it is | Examples |
|---|---|---|
| Pattern | The domain or path the rule applies to | `app.example.com`, `*.example.com/api` |
| Target | The server address or port to send requests to | `3000`, `localhost:3000`, `https://staging.example.com` |
| Note | A name shown above the pattern in the rule list | Local dev, Staging test |

To keep sending requests to the original server and change only the headers, choose "Original" next to Target.

Under Advanced, "Allow CORS" adds CORS headers to responses so the browser doesn't block requests from pages on another origin. It allows only requests from the sites in your rules and from localhost. Turn on "Disable caching" when your changes don't show up. It can't clear files the browser saved before you turned it on, so hard-reload once. Neither option applies to rules set to "Original".

Rules that send to another server point redirects aimed at the target back to your site, and fix cookies the browser would otherwise drop. A cookie set this way stays on the site after you turn the rule off, and can replace the live site's cookie of the same name. To leave addresses as the target sent them, add `--keep-addresses` with `pxs`.

When you add a rule, the ports your dev servers are listening on show up under Target. Click one to fill it in.

"Turn off automatically" in Settings turns the proxy off after the time you choose. It is set to Never by default.

The clock button at the bottom of the panel opens Recent requests: each request's result, where it was sent, and the rule that took it. New requests come in on their own while the screen is open; the pause button stops that, and while you read an opened row or a scrolled list they wait under "N new" instead of moving the list. Type part of an address to find it, show only Problems or the requests that Matched a rule, and click a row for its details, such as the full address and why it failed. In the details, click the rule's name to see only its requests, "Edit this rule" to change it, or, for a request no rule took, "Add a rule for this address" to start one for its host. The line above the list counts what it shows, and the ⋯ menu sorts the slowest first or clears the log.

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

`pxs map` and `pxs rules set` take `--cors` and `--cache-off` for the same two options, and `--response-header K=V` (repeat it for more) to add or replace a response header. Response headers are set only with `pxs`, and they don't apply to "Original" rules either.

They also take `--delay MS` (up to 60000) to wait before asking the target, and `--status CODE` to answer with that status and an empty body without asking the target. Use them to try out a slow or failing server. Neither applies to "Original" rules.

```sh
pxs ports                                   # ports your dev servers are listening on
pxs on --for 2h                             # turn on, then off after 2 hours
pxs map app.example.com 3000 --group local  # add a rule to the "local" group
pxs group use local                         # turn that group's rules on, other groups' off
pxs phone on                                # open the phone connection
pxs log clear                               # clear the recent requests
```

Without `--for`, `pxs on` uses the auto-off time from Settings. `pxs group use` leaves rules in no group alone, and once you have groups the panel shows a menu to switch between them. `pxs phone on` works only while the proxy is on, and a phone still joins by opening the QR code on the Mac's screen.

Run `pxs --help` for every command and option. All commands accept `--json`, which makes them easy to script or hand to an AI agent.

## Build from source

```sh
swift test          # run the tests
scripts/bundle.sh   # build the app
```

The build produces `dist/Proxy Switch.app`.
