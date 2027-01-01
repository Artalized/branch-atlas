# Branch Atlas

Branch Atlas shows the branches of a git repository as a live graph. Select a branch to see what it
brings, and integrate or update it with one click: your tests run, an AI reviews the change, and you
are asked only when the review is not confident enough. The settings of the app (the gear) change
that to always or never, for updates and integrations separately.

It runs on your own computer, on top of [Artalized](https://artalized.com). It is a public beta for
Linux, free and open source.

![A repository in Branch Atlas: main, develop and five task branches as a graph, with one branch selected](doc/branch-atlas.png)

## Start

You need an x64 computer with Ubuntu 22.04 or newer, git,
[Artalized](https://github.com/Artalized/artalized#readme), and Claude Code signed in for the AI
review.

1. Download the newest version from [artalized.com](https://artalized.com/#branch-atlas) and unpack it.
2. In your repository, run the `branch-atlas` file that was in it:

   ```bash
   cd my-project
   ~/Downloads/branch_atlas-0.1.0+2-linux-x64/branch-atlas
   ```

It asks once whether it may set itself up, then opens the app. After that, `branch-atlas` works in
any repository, and the applications menu opens the last one.

## On your phone

There is no download of the Android app yet. You can [build it yourself](doc/packaging.md).

1. Install the Android app.
2. On your computer, in the repository, run `branch-atlas phone`.
3. In the app, tap **Scan code** and point it at the terminal.

The phone and the computer have to be in the same network. For another address, such as that of a
VPN, use `branch-atlas phone --address <address>`. If you lose the phone,
`branch-atlas phone --disconnect` cuts it off.

The connection is encrypted, and the code holds the fingerprint of your computer's certificate, so
the app talks to no other computer. The code also signs the phone in: do not share a picture of it.

## If something does not work

| You see | Do this |
|---|---|
| The phone cannot connect | Allow port 8766 in the firewall of the computer, and check that both are in the same network |
| The app needs system libraries | Install the ones that the message names |
| An integration fails in the review | Sign in to Claude Code: run `claude` |
| Something is missing or was removed | Run `branch-atlas` in the repository again. It repairs only what is missing |

## What it sets up

- the Artalized server, as a user service where the system has them
- your repository as an Artalized project, with the `branch-ops` pack. No file is added to the
  repository itself
- one add-on identity for the desktop and one for the phone, each limited to the projects you opened
- your git name and email for the commits that the pack makes, copied to the private home directory
  of the project's runs

The program is in `~/.local/share/branch-atlas`, its settings in `~/.config/branch-atlas`.

## Work on it

| Part | Tests |
|---|---|
| [app](app/README.md): the Flutter app | `cd app && flutter test` |
| [branch-ops-pack](branch-ops-pack/README.md): reads and merges the branches | `branch-ops-pack/run-tests.sh` |
| `launcher`: the `branch-atlas` command and the phone gateway | `launcher/run-tests.sh` |
| [tool](doc/packaging.md): builds the packages | `tool/run-tests.sh` |

`tool/check.sh` runs all of them. `tool/verify-real-server.sh` also tests the app and the pack against
a real Artalized server. See [CONTRIBUTING.md](CONTRIBUTING.md) for how to submit a change.

## License

[Apache License 2.0](LICENSE). The fonts in `app/assets/fonts` have the SIL Open Font License 1.1.
