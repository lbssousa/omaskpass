set shell := ["bash", "-uc"]

dev_socket := env("XDG_RUNTIME_DIR", "/run/user/1000") / "omaskpass-dev.sock"
plugin_link := env("HOME") / ".config/omarchy/plugins/lbssousa.omaskpass"

default:
    @just --list

# Debug build.
build:
    cargo build

# Unit + integration tests, formatting and clippy.
test:
    cargo test --locked
    node --test tests/field-editor.test.mjs tests/prompt-text.test.mjs
    cargo fmt --check
    cargo clippy --all-targets --locked -- -D warnings

# Protocol tests against the real QML plugin in a throwaway Quickshell
# instance (needs this Wayland session; dialogs flash on screen).
test-plugin:
    cargo test --locked --test plugin -- --ignored

# Fuzz one target (response, sanitize, percent_decode) for `secs` seconds;
# needs `rustup toolchain install nightly` and `cargo install cargo-fuzz`.
# New inputs go to fuzz/corpus/, crashes to fuzz/artifacts/.
fuzz target="response" secs="60":
    mkdir -p fuzz/corpus/{{target}}
    cargo +nightly fuzz run {{target}} fuzz/corpus/{{target}} fuzz/seeds/{{target}} -- -max_total_time={{secs}} -max_len=8192

# Run the dialog in a separate Quickshell instance, listening on its own
# socket, so QML edits only need this restarted — not omarchy-shell. The
# instance's folder is built in a temporary directory from dev/shell.qml, the
# plugin's QML and the shell's Commons and Ui: plugins may not carry symlinks.
dev language="":
    #!/usr/bin/env bash
    set -eu
    dir=$(mktemp -d)
    trap 'rm -rf "$dir"' EXIT
    for f in *.qml *.js i18n; do ln -s "$PWD/$f" "$dir/$f"; done
    ln -s /usr/share/omarchy/shell/Commons /usr/share/omarchy/shell/Ui "$dir/"
    cp dev/shell.qml "$dir/shell.qml"
    if [ -n "{{language}}" ]; then
      export OMARCHY_LANGUAGE_FILE="$dir/language"
      echo "{{language}}" > "$OMARCHY_LANGUAGE_FILE"
    fi
    OMASKPASS_SOCKET={{dev_socket}} quickshell -p "$dir"

# Send a sample request (passphrase, retry, pin, password, username, confirm,
# touch, notify or hostkey) through `just dev`. touch and notify stay up for 5s, then
# get killed the way OpenSSH does it.
try mode="passphrase":
    cargo build -q
    export OMASKPASS_SOCKET={{dev_socket}}; \
    case "{{mode}}" in \
      passphrase) target/debug/omaskpass "Enter passphrase for key '$HOME/.ssh/id_example': "; echo " (exit $?)" ;; \
      retry) target/debug/omaskpass "Bad passphrase, try again for $HOME/.ssh/id_example: "; echo " (exit $?)" ;; \
      pin) target/debug/omaskpass "Enter PIN for ED25519-SK key ~/.ssh/id_ed25519_sk:"; echo " (exit $?)" ;; \
      password) target/debug/omaskpass "$USER@example.com's password: "; echo " (exit $?)" ;; \
      username) target/debug/omaskpass "Username for 'https://github.com': "; echo " (exit $?)" ;; \
      confirm) SSH_ASKPASS_PROMPT=confirm target/debug/omaskpass $'Allow use of key ~/.ssh/id_ed25519?\nKey fingerprint SHA256:example.'; echo "exit $?" ;; \
      hostkey) target/debug/omaskpass $'The authenticity of host \'example.com (192.0.2.1)\' can\'t be established.\nED25519 key fingerprint is: SHA256:example.\nAre you sure you want to continue connecting (yes/no/[fingerprint])? '; echo " (exit $?)" ;; \
      touch) SSH_ASKPASS_PROMPT=none timeout -s TERM 5 target/debug/omaskpass "Confirm user presence for key ED25519-SK SHA256:example"; echo "exit $?" ;; \
      notify) SSH_ASKPASS_PROMPT=none timeout -s TERM 5 target/debug/omaskpass $'A notice from OpenSSH\nwith a second line'; echo "exit $?" ;; \
      *) echo "unknown mode: {{mode}}" >&2; exit 1 ;; \
    esac

# Load this checkout's plugin in the real shell (restarts omarchy-shell: a
# keepLoaded service survives plugin hot-reloads).
link:
    ln -sfn "$PWD" {{plugin_link}}
    omarchy-shell shell rescanPlugins
    omarchy-shell shell enablePlugin lbssousa.omaskpass '{}'
    omarchy-restart-shell

# Build the Arch package into packaging/. --nodeps: cargo usually comes from
# rustup in ~/.cargo, which pacman doesn't know about.
pkg:
    cd packaging && makepkg -f --nodeps

# Build the Nix package (flake.nix) into ./result, running the tests too.
nix:
    nix build -L
