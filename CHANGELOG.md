# Changelog

All notable changes to this project are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and versions
follow [Semantic Versioning](https://semver.org/). Version 0.1.0 was never
tagged.

## [Unreleased]

## [0.6.1] - 2026-12-19

### Fixed
- Git's username prompt over HTTPS (`Username for 'https://github.com':`)
  gets a plain text field, with **Username** in your language as its
  placeholder, instead of a password field. Git runs `SSH_ASKPASS` when no
  other askpass is set, and asks for the username echoed, which never
  reaches the askpass, so omaskpass knows it by its text, as OpenSSH's
  yes/no questions. Git's password prompt stays secret.
- Secret fields that said **Enter response** now say what they want:
  **Enter password** when ssh asks to change the server password (`Enter
  …'s old/new password`, `Retype …`), for ssh-add's lock password (`Enter
  lock password`, `Again`), for Git's `Password for '<url>':` and for a
  server's `(user@host) Password:`; **Enter passphrase** for ssh-keygen's
  new passphrases (`… (empty for no passphrase)`, `Enter same passphrase
  again`, `Enter old passphrase`). Their own words stay in the title pill.

## [0.6.0] - 2026-12-19

### Changed
- Every dialog now has the polkit agent's anatomy. A title pill says what
  is asked for, in your language (Unlock SSH key, Unlock security key, Log
  in over SSH, Verify host key, Accept updated host keys, Allow use of SSH
  key?, Use security key), with the key's path, the account, or the host
  and its fingerprint dimmer under it, in OpenSSH's words. The card under
  it is one row: a field with polkit-like placeholders (Enter passphrase,
  Enter PIN, Enter password), Deny/Allow next to a key icon, or a lone
  icon. A Cancel pill shows under it once the pointer moves. Prompts that
  OpenSSH doesn't write from its own fixed text, a server's among them,
  keep their own words in the pill.
- A security key's touch shows the polkit agent's own security key icon
  in a small square. It no longer pulses, and the "Touch your security
  key" title is gone.
- A FIDO key that needs its PIN (verify-required) gets the PIN card, and
  then the security key square while it waits for the touch: ssh-agent
  asks for both at once ("Enter PIN and confirm user presence") and
  nothing more for the touch. The square goes when OpenSSH's
  `ssh-sk-helper` is done with the key, on Escape or a click, or after
  30 seconds.
- The option to save a passphrase now reads "Save in keyring".
- OpenSSH's other notifications are ordinary shell notifications
  (`notify-send`) and no longer take the dialog, so a passphrase asked
  meanwhile isn't refused. Without `notify-send` they show in the dialog
  with Dismiss, as before.
- The dialog is mirrored in right-to-left languages, and its animations
  follow the shell's animation speed.

### Added
- A passphrase or yes/no answer that OpenSSH asks for again, after a wrong
  one, opens with polkit's failure feedback: a red border, a shake and
  "Wrong".

## [0.5.0] - 2026-12-13

### Added
- The dialog can save a key's passphrase in your keyring (GNOME Keyring, oo7,
  KWallet or any other Secret Service), and omaskpass then answers without
  asking. It's off until you turn it on in the prompt, and it uses the same
  entries as GNOME's SSH agent: passphrases saved there now work here too,
  and the other way round. A passphrase is only saved, or used, after it
  unlocks the key. PINs and server passwords are never saved. See "Saved
  passphrases" in the README, which also says how to turn it off.

### Changed
- The Arch package now depends on `libsecret` (for `secret-tool`) and
  `openssh` (for `ssh-keygen`).

### Fixed
- The dialog's colours no longer depend on which `Color` QML picks: Qt 6.12
  has one of its own, which could hide the shell's and leave the dialog
  black. Seen only outside the shell (`just dev`).
- The NixOS module no longer replaces what is already at
  `~/.config/omarchy/plugins/<id>`. Its `L+` tmpfiles rule removed an
  existing checkout, with any local files or edits, to put its link there.
  A systemd user service now makes the link at login only where nothing is
  (never replacing what appears meanwhile), and moves only the link it made
  itself, recorded in `~/.local/state/omarchy-plugin-link/<id>`. A real
  folder or a link of your own, even one pinned to a package in the Nix
  store, stays. Found in the Omarchy plugin marketplace's review.
- Upgrading from the `L+` rule: its link isn't recorded, so the service
  leaves it until the package it points at is garbage-collected, then moves
  it. To switch at once, remove `~/.config/omarchy/plugins/<id>` and log in
  again (or run `systemctl --user start omarchy-plugin-link-<id>`).
- The NixOS module's link service no longer loses a race with whoever changes
  `~/.config/omarchy/plugins/<id>` at the same moment. It doesn't make its
  link inside a folder that just appeared there, and it moves its link with an
  atomic swap, putting back what it finds if that isn't its link. Where `mv`
  or the file system can't swap (coreutils before 9.5, some network file
  systems), the link stays as it is. Found in the Omarchy plugin
  marketplace's review of omapin, which shares the script.

## [0.4.5] - 2026-11-12

### Fixed
- The answer field of OpenSSH's yes/no questions (host keys) no longer
  suggests translated answers ("sim ou não" in Portuguese): OpenSSH only
  accepts the English words, so it now shows them as OpenSSH's own
  question writes them, `yes/no/[fingerprint]` or `yes/no`, in every
  language. The `askpass.yesNo` and `askpass.yesNoFingerprint` strings are
  gone from `i18n/`.

## [0.4.4] - 2026-11-12

### Security
- The dialog's fields no longer let Qt read the clipboard. Qt 6.12.0 (what
  Arch ships) has every writable `TextInput` read the full clipboard text
  whenever the clipboard changes, without a paste, and a paste reads it
  synchronously too; both reads have no size cap, so another Wayland
  client offering oversized or endless text could stall the whole shell.
  The fields are now read-only, which turns off every clipboard path
  (automatic reads, the paste keys, middle click), and `FieldEditor.js`
  does the typing. Pasting into the dialog is no longer possible.
  Reported in the Omarchy plugin marketplace review (omacom/omarchy-plugin-marketplace#14672).

### Changed
- A read-only field gets no input method, so dead keys are composed by
  the field itself: a dead key and a letter make the accented letter, a
  dead key and Space (or the dead key twice) the accent alone, and ´ + c
  is ç in Portuguese locales. Input method scripts (CJK and others) remain
  unavailable, as in any password field.

## [0.4.3] - 2026-11-10

### Added
- Translations for all Omarchy languages (`i18n/`) following the shell's
  display language (`Commons.Translations`), localizing texts such as
  "Touch your security key", "Deny", "Allow", "Dismiss", "Passphrase",
  "PIN", and yes/no placeholders.

## [0.4.2] - 2026-11-10

### Changed
- Set the dialog's Wayland layer namespace to `omarchy-polkit` so Hyprland
  applies background blur and darkening, matching the polkit agent dialog.

## [0.4.1] - 2026-10-28

### Changed
- The Arch package installs only the `omaskpass` binary, no longer a copy of
  the shell plugin in `/usr/share/omaskpass/plugin`: on Omarchy the plugin
  comes from the Omarchy plugin marketplace (`omarchy plugin add
  https://github.com/lbssousa/omaskpass.git`), as the install message and
  the README now say. Before upgrading, replace a link to the old copy
  with the marketplace's clone. The Nix package still ships the plugin
  for the flake's modules.

## [0.4.0] - 2026-10-27

### Changed
- The shell plugin moved from `plugin/` to the repository root
  (`manifest.json`, `SshAskpassService.qml`, `SshAskpassDialog.qml`), so
  the Omarchy plugin marketplace and `omarchy plugin add` can install it.
  The packages install the same files to the same place
  (`share/omaskpass/plugin`). The manifest gains `license`, `homepage`,
  `repository` and `keywords`.
- `dev/` no longer carries symlinks, which plugins may not have: `just dev`
  and `just test-plugin` build their Quickshell folder in a temporary
  directory. `just link` links the checkout itself and rescans the shell's
  plugins.

### Added
- README sections on installing the plugin alone (`omarchy plugin add`)
  and on removing omaskpass.
- Flake modules for NixOS (`nixosModules.default`) and Home Manager
  (`homeModules.default`, also as `homeManagerModules`), both as
  `programs.omaskpass`. They install the package and do the README's
  per-user steps.

## [0.3.1] - 2026-10-20

### Added
- Packaging: an Arch package (`packaging/PKGBUILD`, `just pkg`) and a Nix
  flake (`flake.nix`, `nix/package.nix`, `just nix`) with
  `packages.<system>.default`, `overlays.default`, a dev shell and
  `nix flake check`. Both install the binary as `bin/omaskpass` and the
  shell plugin under `share/omaskpass/plugin`, the same layout as omapin.
- `just link` loads the checkout's plugin in the real shell.

## [0.3.0] - 2026-10-20

### Changed
- Renamed from ssh-askpass-omarchy to omaskpass, along with the GitHub
  repository (`lbssousa/omaskpass`; the old URL redirects). Everything
  named after the project changes with it:
  - binary: `omaskpass`;
  - socket: `$XDG_RUNTIME_DIR/omaskpass.sock`;
  - environment variable: `OMASKPASS_SOCKET`;
  - shell plugin id: `lbssousa.omaskpass`;
  - Wayland layer namespace of the dialog: `omaskpass` (was
    `omarchy-ssh-askpass`).

  To upgrade, replace the `~/.config/omarchy/plugins/lbssousa.ssh_askpass`
  link with one named `lbssousa.omaskpass`, enable `lbssousa.omaskpass`
  and point `SSH_ASKPASS` at the new binary.

### Added
- **Host key questions in plain text.** OpenSSH's yes/no questions
  ("Are you sure you want to continue connecting
  (yes/no/[fingerprint])?", "Please type 'yes' or 'no':",
  "Accept updated hostkeys? (yes/no):") are asked in a visible text field
  instead of a password field. OpenSSH gives the askpass no hint for them,
  so they are recognized by their text; a question inside a key path keeps
  the password field.
- Protocol v3: the new `text` mode. A plugin and a binary from different
  versions refuse each other.

### Fixed
- A host key prompt that lists many other names for the key no longer
  loses its question to the 6-line limit: the question always stays on the
  last line.

## [0.2.0] - 2026-10-02

### Added
- **Security key touch prompt.** When OpenSSH runs the askpass with
  `SSH_ASKPASS_PROMPT=none` for "Confirm user presence for key …", the
  dialog shows a pulsing key and "Touch your security key" until OpenSSH
  kills the askpass. Other notifications get a message with **Dismiss**.
- **Key use confirmations.** `SSH_ASKPASS_PROMPT=confirm` (`ssh-add -c`)
  shows **Deny** / **Allow**. It used to show a passphrase field, and any
  Enter allowed the use.
- Protocol v2: requests carry a `mode` (`passphrase`, `confirm`, `notify`).
  A plugin and a binary from different versions refuse each other.
- Integration tests against a fake dialog (`tests/askpass.rs`), protocol
  tests against the real QML plugin (`tests/plugin.rs`, `just test-plugin`)
  and cargo-fuzz targets for the reply parser, the prompt cleaner and the
  passphrase decoding (`fuzz/`, `just fuzz`).
- GitHub security tooling: CI, CodeQL, cargo-deny, OpenSSF Scorecard,
  Dependabot and fuzzing workflows, a security policy and a contribution
  guide.

### Security
- The binary is non-dumpable (no core dumps, no same-uid ptrace) and locks
  its memory (`mlockall`).
- The passphrase is written to stdout through an unbuffered file. It used
  to pass through std's stdout buffer, which kept a copy of it unwiped.
- Confirmations fail closed: only a literal `ok` allows; errors, a busy
  shell, a closed connection or garbage deny. **Deny** is the default
  button and Enter never allows.
- A passphrase reply with JSON escapes is refused instead of unescaped
  into unwiped scratch memory, and `ok` without a password is an error.
- The prompt is cleaned before it is shown: control characters,
  bidirectional overrides, zero-width characters and line separators are
  removed, blank lines collapse, and it is cut to 6 lines and 2000 bytes.
  What the dialog sends back is never echoed to stderr; failures are
  reported as fixed texts.
- A prompt that isn't valid UTF-8 no longer aborts the binary (the build
  uses `panic = "abort"`).
- The plugin refuses requests with a non-string or overlong prompt and
  lowers its request size limit to 16 KiB. It only hands the typed text over
  for an answered passphrase prompt.
- The crate forbids `unsafe` code (`#![forbid(unsafe_code)]`).
- `Cargo.lock` is now tracked, so builds and CI use the audited versions.
