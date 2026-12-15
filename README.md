# Proxy Switch

[한국어](README.ko.md)

A proxy app for macOS that keeps a live website's address as it is and sends only the HTTPS requests you pick to a local dev server or another server.

Turn it on and off from the menu bar, or use the bundled command-line tool, `pxs`.

![Rule list](docs/images/panel.png)

## When to use it

- **Local development:** open `app.example.com` in the browser and see what is running on `localhost:3000`.
- **Change one path:** send only the requests for a chosen path to a staging server.
- **Add request headers:** keep the server and address, and just add headers to the request.

Only the sites in your rules go through the proxy. All other traffic is left alone.

## Install

Requires macOS 26 or later. Runs on Apple Silicon and Intel.

1. Download the `.dmg` from [Releases](https://github.com/ukkiee/proxy-switch/releases) and move Proxy Switch into the Applications folder.
2. If macOS blocks the first launch, open System Settings → Privacy & Security and click Open Anyway.
3. Approve the certificate when asked. You only do this once.

The certificate is needed to handle HTTPS requests. It is created on your Mac and never leaves it.

## Usage

Click the Proxy Switch icon in the menu bar, add a rule, and turn the switch on. The app is in Korean when Korean is the first language in your Mac's preferred languages, and in English otherwise.

![Rule editor](docs/images/edit.png)

| Field | What it is | Examples |
|---|---|---|
| Pattern | The domain or path the rule applies to | `app.example.com`, `*.example.com/api` |
| Target | The server address or port to send requests to | `3000`, `localhost:3000`, `https://staging.example.com` |
| Note | A name shown above the pattern in the rule list | Local dev, Staging test |

To keep sending requests to the original server and change only the headers, choose "Original" next to Target.

## Command-line tool

`pxs` adds rules and turns the proxy on and off from the terminal.

```sh
pxs map app.example.com 3000  # add a rule that sends to the local server
pxs on                        # turn on
pxs status                    # show status
pxs off                       # turn off
```

Run `pxs --help` for every command and option. All commands accept `--json`, which makes them easy to script or hand to an AI agent.

## Build from source

```sh
swift test          # run the tests
scripts/bundle.sh   # build the app
```

The build produces `dist/Proxy Switch.app`.
