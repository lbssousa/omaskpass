# omaskpass

[![ci](https://github.com/lbssousa/omaskpass/actions/workflows/ci.yml/badge.svg)](https://github.com/lbssousa/omaskpass/actions/workflows/ci.yml)
[![OpenSSF Scorecard](https://api.scorecard.dev/projects/github.com/lbssousa/omaskpass/badge)](https://scorecard.dev/viewer/?uri=github.com/lbssousa/omaskpass)

An SSH Askpass dialog for the Omarchy shell, styled like the polkit agent.
It asks for passphrases and FIDO PINs, asks OpenSSH's yes/no host key
questions, confirms `ssh-add -c` key uses, and shows security key touch
requests, in the same overlay as the shell's polkit agent.

Every dialog has the polkit agent's anatomy: a title pill saying what is
asked for (**Unlock SSH key**, **Verify host key**, **Use security key**…,
in your language) with the key, account or host it's about under it in
OpenSSH's own words; a one-row card (a field, **Deny** / **Allow**, or
polkit's own security key icon); and a **Cancel** pill under it once the
pointer moves. Escape cancels too. Prompts OpenSSH doesn't write from its
own fixed text (a server's keyboard-interactive questions, for one) keep
their own words in the pill, untranslated.

omaskpass was called **ssh-askpass-omarchy** until 0.2.0. The binary,
socket, environment variable (`SSH_ASKPASS_OMARCHY_SOCKET` →
`OMASKPASS_SOCKET`) and shell plugin (`lbssousa.ssh_askpass` →
`lbssousa.omaskpass`) were renamed with it; see
[CHANGELOG.md](CHANGELOG.md) for upgrading.

## How it works

This consists of two parts:
1. An Omarchy (Quickshell) plugin (`lbssousa.omaskpass`: `manifest.json` and the QML and JavaScript files at the repository root) that listens on a UNIX socket for passphrase requests and displays the UI dialog.
2. A Rust binary (`omaskpass`) that is executed by OpenSSH. It receives the prompt message as an argument, forwards it to the plugin's socket via JSON, waits for the user input, and outputs the resulting passphrase to stdout.

## Modes

OpenSSH tells the askpass what it wants through `SSH_ASKPASS_PROMPT`:

| `SSH_ASKPASS_PROMPT` | When | Dialog | Result |
|---|---|---|---|
| unset | passphrases, FIDO PINs (`Enter PIN for … key …`), server passwords | password field; a passphrase asked again (`Bad passphrase, try again…`) opens marked wrong, as polkit's | passphrase on stdout |
| unset, prompt is a yes/no question | unknown host keys (`Are you sure you want to continue connecting (yes/no/[fingerprint])?`), `UpdateHostKeys=ask` | plain text field | answer on stdout |
| unset, prompt is Git's username prompt | Git over HTTPS with this as its askpass (`GIT_ASKPASS`, `core.askPass` or `SSH_ASKPASS`): `Username for 'https://github.com':` | plain text field, **Username** in your language as its placeholder | username on stdout |
| `confirm` | ssh-agent using a key added with `ssh-add -c` | **Deny** / **Allow** (Enter does not allow) | exit 0 allows, exit 1 denies |
| `none` | notifications, e.g. `Confirm user presence for key …` | polkit's security key icon for user-presence prompts; otherwise an ordinary shell notification (`notify-send`), which leaves the dialog free | OpenSSH kills the askpass (SIGTERM) when it's done, which closes the dialog (a notification already on screen stays until it expires); dismissing a notification exits 1. Without `notify-send`, the message shows in the dialog with **Dismiss** |

OpenSSH asks its yes/no questions with the answer echoed, but that
never reaches the askpass: it gets no hint, as for a passphrase. So the
binary recognizes them by their text: a prompt whose last line is
`Are you sure you want to continue connecting (yes/no/[fingerprint])?` or
`… (yes/no)?`, or a prompt that is exactly `Please type 'yes' or 'no':`,
`Please type 'yes', 'no' or the fingerprint:` or
`Accept updated hostkeys? (yes/no):`. Passphrase and PIN prompts end in
`:` right after a key path, which may hold a newline, so `:` questions
only count as the whole prompt. The question always stays on the
prompt's last line, however many other names for the key OpenSSH lists above it.

Git asks for an HTTPS username the same way. A prompt that is exactly
`Username for '<url>':` or `Username:`, on one line, gets the text field;
anything else, Git's `Password for '<url>':` included, stays secret.
A server's keyboard-interactive prompt (`(user@host) …`) stays secret even
when the server wants the answer shown: OpenSSH never tells the askpass.

Secret fields say what they want in their placeholder: **Enter passphrase**
for a key's passphrase, ssh-keygen's new one included; **Enter PIN**; and
**Enter password** for a login, a password change, ssh-add's lock password,
Git's password and a server's `Password:`. Anything else says **Enter
response**.

The touch dialog shows up only when OpenSSH runs the askpass, never for other
FIDO uses such as WebAuthn in a browser. If ssh-agent does the signing, it
needs `SSH_ASKPASS` in its environment too. Agents that don't run an askpass
(Proton Pass, for example) show nothing.

Stock OpenSSH also prints the touch request to the terminal, instead of
running the askpass, whenever ssh runs in one, even with
`SSH_ASKPASS_REQUIRE=prefer`.

### Saved passphrases

The dialog can save a key's passphrase in your keyring, and omaskpass then
answers OpenSSH without asking. The option is off for every prompt until
you turn it on (**Save in keyring** under the field: click it, or Tab
and Space).

- **Keyrings:** anything that provides the Secret Service
  (`org.freedesktop.secrets`): GNOME Keyring, oo7, KWallet. omaskpass
  reaches it through libsecret's `secret-tool`; `OMASKPASS_SECRET_TOOL`
  picks another program. Without a keyring, the dialog asks as usual.
- **Shared with GNOME:** entries are the same as those of GNOME's SSH agent
  (`gcr-ssh-agent`), so each uses what the other saved.
- **Only key passphrases:** when `ssh`, `ssh-add` or `ssh-keygen` ask for the
  passphrase of an existing key file. PINs, server passwords and new
  passphrases are never saved. `ssh` cuts long paths in its prompt, so the
  option doesn't show for paths of 100 bytes or more; `ssh-add` doesn't.
- **Wrong passphrases:** omaskpass tries the passphrase on the key
  (`ssh-keygen -y`) before saving it, and again before using a saved one.
  If it no longer unlocks the key, the dialog asks, and saving replaces it.
  Each try takes as long as unlocking the key does.
- **Forget one:** `secret-tool clear xdg:schema
  org.freedesktop.Secret.Generic unique ssh-store:<path of the key>`, or
  delete its "Unlock password for: …" entry in your keyring's app.
- **Turn it off:** set `OMASKPASS_SECRET_TOOL` to nothing
  (`OMASKPASS_SECRET_TOOL=`) next to `SSH_ASKPASS`.

If your SSH agent is GNOME's, it asks for the keys in `~/.ssh` in its own
dialog, not through omaskpass.

### Protocol between the two halves (v3)

Request: `{"v":3,"mode":"passphrase"|"text"|"confirm"|"notify","prompt":"…","save"?}`

Response: `{"result":"ok"|"cancel"|"busy"|"error","password"?,"save"?,"message"?}`.
`password` (percent-encoded) is only sent in `passphrase` and `text`
modes; in `text` mode it holds the answer to the question. `save: true`
offers to save the passphrase, and in the response asks for it. The plugin
refuses other protocol versions and unknown modes.

### Security notes

See [SECURITY.md](SECURITY.md) for the threat model and how to report a
vulnerability. In short:

- **Memory:** the binary locks its memory (`mlockall`) and turns off core
  dumps and ptrace (non-dumpable). Every copy of the passphrase it makes
  lives in a zeroized buffer: the socket read buffer and the decoded
  passphrase. It writes to stdout unbuffered, so no stdio buffer keeps it.
- **Saved passphrases:** only when you ask. They go to `secret-tool` and
  `ssh-keygen` over pipes, never as arguments. Once saved, any program
  running as you can read them while the keyring is unlocked.
- **Socket:** it lives in the user's 0700 runtime directory, and the
  binary checks that the listening peer runs as the same user.
- **Confirmations fail closed:** only a literal `ok` allows. **Deny** is
  the default button and Enter never allows.
- **Displayed text:** the prompt is stripped of control characters,
  text-reordering and zero-width characters, limited in size, and rendered
  as plain text, never rich text.
- **Questions in plain text:** a server's keyboard-interactive prompts
  (`(user@host) …`) reach the askpass without a hint too, and the server
  writes them. One can end in an OpenSSH question line and get a visible
  field. What's typed there goes to that server anyway.
- **Inside omarchy-shell:** the passphrase goes through a QML `TextInput`
  and the JavaScript heap, which can't be wiped. The field is cleared as
  soon as the answer is sent. This is the same trade-off as the polkit
  dialog.

## Install

The askpass needs both halves: the `omaskpass` binary, which OpenSSH runs,
and the shell plugin. The Arch package installs only the binary
(`bin/omaskpass`): on Omarchy the plugin comes from the Omarchy plugin
marketplace (see [The plugin](#the-plugin)). The Nix package installs
both, the plugin in `share/omaskpass/plugin`, which the flake's modules
link. Install one of them, then do the per-user steps.

### Arch/Omarchy (PKGBUILD)

```sh
just pkg                                  # packaging/omaskpass-*.pkg.tar.zst
sudo pacman -U packaging/omaskpass-*.pkg.tar.zst
```

The prefix is `/usr`.

### Nix (flake)

```sh
nix profile add github:lbssousa/omaskpass
```

The prefix is `~/.nix-profile`. In a flake, use `packages.<system>.default`
or the `overlays.default` overlay (`pkgs.omaskpass`).

The flake also has modules that do the per-user steps below, both as
`programs.omaskpass`:

- `homeModules.default` (Home Manager, also standalone on Omarchy):
  installs the package, links the plugin into
  `~/.config/omarchy/plugins/`, sets `SSH_ASKPASS` and
  `SSH_ASKPASS_REQUIRE` (`programs.omaskpass.require`, `prefer` by
  default) for login shells and, through `~/.config/environment.d`, the
  systemd user session, and enables the plugin in the running shell on
  activation (`programs.omaskpass.enablePlugin`).
- `nixosModules.default`: installs the package, sets `SSH_ASKPASS`
  (`programs.ssh.askPassword`) and `SSH_ASKPASS_REQUIRE`
  (`programs.omaskpass.require`) for every session, and links the plugin
  for every user (a systemd user service, at every login, that only ever
  moves the link it made itself; a folder of your own there, or a link
  of your own, stays as it is). Enable the plugin in the shell yourself,
  or with the Home Manager module.

```nix
{
  inputs.omaskpass.url = "github:lbssousa/omaskpass";
  # Home Manager:
  #   imports = [ inputs.omaskpass.homeModules.default ];
  #   programs.omaskpass.enable = true;
}
```

### Per user

With `prefix` set to `/usr` or `$HOME/.nix-profile`:

```sh
omarchy plugin add https://github.com/lbssousa/omaskpass.git --enable   # the plugin, see below
mkdir -p ~/.config/environment.d
printf 'SSH_ASKPASS=%s\nSSH_ASKPASS_REQUIRE=prefer\n' "$prefix/bin/omaskpass" \
  > ~/.config/environment.d/90-ssh-askpass.conf
```

Then log in again, so that the session (and ssh-agent) gets
`SSH_ASKPASS`. `SSH_ASKPASS_REQUIRE=prefer` makes ssh use the askpass even
when it runs in a terminal.

### The plugin

The repository root is also the plugin, so the Omarchy plugin marketplace
and `omarchy plugin add` can install it:

```sh
omarchy plugin add https://github.com/lbssousa/omaskpass.git --enable
```

That installs only the dialog: it still needs the `omaskpass` binary from
one of the packages above, and the `environment.d` file. With the Nix
package, link its `share/omaskpass/plugin` there instead (the flake's
modules do), not both. Update with `omarchy plugin update
lbssousa.omaskpass`.

## Remove

Undo the per-user steps, then remove the package:

```sh
rm ~/.config/environment.d/90-ssh-askpass.conf
omarchy plugin remove lbssousa.omaskpass   # deletes the cloned plugin, or unlinks the Nix one
sudo pacman -R omaskpass                    # or: nix profile remove omaskpass
```

With the flake modules, set `programs.omaskpass.enable = false` and switch
instead. Log in again: ssh goes back to asking in the terminal.

## Releases

`main` only takes squash-merged pull requests, which GitHub signs with its
own key. A release is therefore a **GPG-signed tag** made by the maintainer
on the merged commit. Check one with `git verify-tag vX.Y.Z` after
importing the maintainer's public key.

1. Open a PR that bumps the version in `Cargo.toml` (then run
   `cargo update -w`), `packaging/PKGBUILD` and `manifest.json`.
   The same PR turns the "Unreleased" section of
   [CHANGELOG.md](CHANGELOG.md) into the new version's release notes.
   Merge it.
2. Tag the merge commit and push the tag:
   ```sh
   git switch main && git pull
   git tag -s vX.Y.Z -m "omaskpass X.Y.Z"
   git push origin vX.Y.Z
   ```

## Development

| Recipe | What it does |
|---|---|
| `just test` | Unit tests, integration tests against a fake dialog, the fields' typing (`FieldEditor.js`, with Node), `cargo fmt --check` and clippy |
| `just test-plugin` | Protocol tests against the real QML plugin in a throwaway Quickshell instance (needs the Wayland session; dialogs flash on screen) |
| `just fuzz [target] [secs]` | Fuzzes the reply parser, the prompt cleaner or the passphrase decoder with cargo-fuzz (needs nightly Rust and `cargo install cargo-fuzz`) |
| `just dev` | Runs the dialog in a separate Quickshell instance on its own socket (from `dev/shell.qml`, built in a temporary folder that links the plugin's QML and the shell's `Commons`/`Ui`; the checkout carries no symlinks, which plugins may not have) |
| `just try [mode]` | Sends a sample `passphrase`, `confirm`, `hostkey` or `touch` request through the `just dev` instance |
| `just link` | Loads this checkout's plugin in the real shell (restarts omarchy-shell) |
| `just pkg` | Builds the Arch package |
| `just nix` | Builds the Nix package into `./result` (runs the tests too) |

## Feedback and contributing

- **Bugs and feature requests:** [GitHub issues](https://github.com/lbssousa/omaskpass/issues).
- **Security vulnerabilities:** report them privately, as described in
  [SECURITY.md](SECURITY.md).
- **Contributions:** pull requests are welcome. See
  [CONTRIBUTING.md](CONTRIBUTING.md) for the rules: tests with every change,
  signed commits, and CI passing.
- **Release notes:** [CHANGELOG.md](CHANGELOG.md).

## License

[MIT](LICENSE).
