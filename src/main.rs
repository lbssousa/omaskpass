#![forbid(unsafe_code)]

use std::env;
use std::fs::File;
use std::io::{self, Write};
use std::os::fd::AsFd;
use std::process;

use omaskpass::keyring::{self, Key, Keyring};
use omaskpass::request::{Mode, encode_request};
use omaskpass::secret;
use omaskpass::shell::{MAX_RESPONSE_BYTES, Outcome, connect, parse_response, read_response_line};
use zeroize::Zeroizing;

/// Reports a failure and exits. Only our own fixed texts and errors from
/// the operating system get here; nothing the dialog sent does.
fn fail(msg: impl std::fmt::Display) -> ! {
    eprintln!("omaskpass: {msg}");
    process::exit(1);
}

/// Prints the passphrase straight to fd 1 through an unbuffered File: std's
/// stdout buffer would keep a copy of it around unwiped.
fn print(secret: &[u8]) {
    let stdout = io::stdout().as_fd().try_clone_to_owned().map(File::from);
    if stdout.and_then(|mut out| out.write_all(secret)).is_err() {
        process::exit(1);
    }
}

/// Run by ssh-keygen while `keyring::unlocks` tries a passphrase.
fn relay() -> ! {
    let stdio = io::stdin()
        .as_fd()
        .try_clone_to_owned()
        .and_then(|input| Ok((input, io::stdout().as_fd().try_clone_to_owned()?)));
    let done =
        stdio.and_then(|(input, out)| keyring::relay(&mut File::from(input), &mut File::from(out)));
    process::exit(done.is_err().into());
}

fn main() {
    secret::harden();
    if env::var_os(keyring::RELAY_VAR).is_some() {
        relay();
    }
    secret::forbid_child_core_dumps();

    let mode = Mode::from_prompt_hint(env::var_os("SSH_ASKPASS_PROMPT").as_deref());
    // The prompt can hold anything (a key comment, say), so it isn't
    // assumed to be UTF-8.
    let raw_prompt = env::args_os().nth(1);
    let prompt = raw_prompt
        .as_deref()
        .map(|arg| arg.to_string_lossy().into_owned())
        .unwrap_or_else(|| match mode {
            Mode::Passphrase => "Enter password:".into(),
            Mode::Confirm | Mode::Notify | Mode::Text => String::new(),
        });
    // OpenSSH sends no hint for its yes/no questions; their text tells.
    let mode = mode.for_prompt(&prompt);

    // Only a key's passphrase can be saved, never a PIN or a password.
    let mut keyring = Keyring::from_env();
    let key = raw_prompt
        .filter(|_| mode == Mode::Passphrase && keyring.is_enabled())
        .and_then(|prompt| Key::from_prompt(&prompt));
    if let Some(key) = key.as_ref().filter(|key| !key.retry)
        && let Some(saved) = keyring.lookup(key)
    {
        if keyring::unlocks(key, &saved) {
            print(&saved);
            return;
        }
        eprintln!("omaskpass: the saved passphrase doesn't unlock this key");
    }
    let offer_save = key.is_some() && keyring.is_enabled();

    let mut stream = match connect() {
        Ok(s) => s,
        // A notification is best-effort: OpenSSH carries on (and the key
        // still waits for its touch) whether or not we show anything.
        Err(_) if mode == Mode::Notify => process::exit(1),
        Err(err) => fail(format_args!("could not connect to shell dialog: {err}")),
    };

    if let Err(err) = stream.write_all(&encode_request(mode, &prompt, offer_save)) {
        fail(format_args!("failed to send request: {err}"));
    }

    // In notify mode this blocks until OpenSSH kills us with SIGTERM once the
    // key is touched; closing the socket on exit closes the dialog.
    let mut buf = Zeroizing::new(vec![0u8; MAX_RESPONSE_BYTES]);
    let end = match read_response_line(&mut stream, &mut buf) {
        Ok(Some(end)) => end,
        Ok(None) => fail("dialog went away"),
        Err(err) => fail(format_args!("read error: {err}")),
    };

    match parse_response(mode, &buf[..end]) {
        Ok(Outcome::Passphrase { secret, save }) => {
            print(&secret);
            // ssh waits for us to exit, so this still happens before it
            // goes on. A wrong passphrase isn't saved; ssh asks again.
            if let Some(key) = key.filter(|_| save && offer_save)
                && keyring::unlocks(&key, &secret)
            {
                keyring.store(&key, &secret);
            }
        }
        Ok(Outcome::Accepted) => {}
        Ok(Outcome::Rejected(Some(reason))) => fail(reason.text()),
        Ok(Outcome::Rejected(None)) => process::exit(1),
        Err(err) => fail(err.describe()),
    }
}
