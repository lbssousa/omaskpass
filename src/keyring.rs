//! Key passphrases saved in the user's keyring, shared with GNOME's SSH
//! agent (gcr-ssh-agent): same schema and attribute as its own.
//!
//! The keyring is whatever provides the Secret Service
//! (org.freedesktop.secrets): GNOME Keyring, oo7, KWallet's ksecretd. It is
//! reached through libsecret's `secret-tool`, which takes and gives the
//! passphrase over pipes, never as an argument.
//!
//! OpenSSH repeats the same prompt after a wrong passphrase, so a wrong one
//! coming from the keyring would be tried until ssh gave up, without a
//! dialog. Hence a passphrase is only saved, and only used, after it unlocks
//! the key file (see [`unlocks`]).

use std::env;
use std::ffi::{OsStr, OsString};
use std::io::{self, Read, Write};
use std::os::unix::ffi::OsStrExt;
use std::path::PathBuf;
use std::process::{Child, Command, Stdio};

use zeroize::Zeroizing;

use crate::text::sanitize_prompt;

const SCHEMA: &str = "org.freedesktop.Secret.Generic";

/// `secret-tool store` reads no more than 8 KiB, and cuts the rest.
pub const MAX_SECRET_BYTES: usize = 8 * 1024 - 1;
const MAX_STDERR_BYTES: u64 = 1024;

/// ssh cuts the key's path to this many bytes in its prompt.
const SSH_PATH_BYTES: usize = 100;

/// Set for the copy of this program that ssh-keygen runs as its askpass, in
/// [`unlocks`]: it only hands over what it gets on stdin.
pub const RELAY_VAR: &str = "OMASKPASS_RELAY";

/// A key whose passphrase OpenSSH asks for.
#[derive(Debug, PartialEq, Eq)]
pub struct Key {
    path: PathBuf,
    /// ssh-add is asking again, after a wrong passphrase.
    pub retry: bool,
}

impl Key {
    /// The key a prompt is about, if it is one of OpenSSH's prompts for an
    /// existing key's passphrase and the key is there. PINs, passwords, new
    /// passphrases and anything else give `None`: they're never saved.
    pub fn from_prompt(prompt: &OsStr) -> Option<Self> {
        let (path, retry) = split_prompt(prompt.as_bytes())?;
        // secret-tool takes attributes as UTF-8.
        let path = std::str::from_utf8(path).ok()?;
        if path.is_empty() || path.chars().any(char::is_control) {
            return None;
        }
        let path = std::path::absolute(path).ok()?;
        path.metadata()
            .ok()?
            .is_file()
            .then_some(Self { path, retry })
    }

    fn attribute(&self) -> String {
        format!("ssh-store:{}", self.path.display())
    }
}

/// The path in a passphrase prompt, and whether it's asked again.
fn split_prompt(prompt: &[u8]) -> Option<(&[u8], bool)> {
    let prompt = prompt.strip_suffix(b" ").unwrap_or(prompt);
    let prompt = prompt.strip_suffix(b":")?;
    if let Some(path) = prompt.strip_prefix(b"Bad passphrase, try again for ") {
        return Some((without_confirm(path), true));
    }
    let rest = prompt.strip_prefix(b"Enter passphrase for ")?;
    // ssh
    if let Some(path) = rest.strip_prefix(b"key '") {
        let path = path.strip_suffix(b"'")?;
        // Possibly cut, and then the path of something else.
        return (path.len() < SSH_PATH_BYTES).then_some((path, false));
    }
    // ssh-keygen. For a new passphrase, it adds "(empty for no passphrase)".
    if let Some(path) = rest.strip_prefix(b"\"") {
        return Some((path.strip_suffix(b"\"")?, false));
    }
    // ssh-add. "PKCS#11" asks for a token's PIN.
    (rest != b"PKCS#11").then_some((without_confirm(rest), false))
}

fn without_confirm(path: &[u8]) -> &[u8] {
    path.strip_suffix(b" (will confirm each use)")
        .unwrap_or(path)
}

/// Whether the passphrase unlocks the key: ssh-keygen tries it, reading it
/// from a pipe through a copy of this program (see [`RELAY_VAR`]).
pub fn unlocks(key: &Key, secret: &[u8]) -> bool {
    try_unlock(key, secret).unwrap_or(false)
}

fn try_unlock(key: &Key, secret: &[u8]) -> io::Result<bool> {
    let program =
        env::var_os("OMASKPASS_SSH_KEYGEN").unwrap_or_else(|| "/usr/bin/ssh-keygen".into());
    let mut child = Command::new(program)
        .args(["-y", "-f"])
        .arg(&key.path)
        .env("SSH_ASKPASS", env::current_exe()?)
        .env("SSH_ASKPASS_REQUIRE", "force")
        .env_remove("SSH_ASKPASS_PROMPT")
        .env(RELAY_VAR, "1")
        .stdin(Stdio::piped())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .spawn()?;
    // ssh-keygen may exit without reading it. Dropping the pipe ends the input.
    let written = match child.stdin.take() {
        Some(mut input) => input.write_all(secret),
        None => Err(io::Error::other("no input")),
    };
    Ok(child.wait()?.success() && written.is_ok())
}

/// What the copy run by ssh-keygen does: stdin to stdout.
pub fn relay(input: &mut impl Read, output: &mut impl Write) -> io::Result<()> {
    output.write_all(&read_secret(input)?)
}

pub struct Keyring {
    program: Option<OsString>,
}

impl Keyring {
    /// An empty `OMASKPASS_SECRET_TOOL` turns the keyring off.
    pub fn from_env() -> Self {
        let program =
            env::var_os("OMASKPASS_SECRET_TOOL").unwrap_or_else(|| "/usr/bin/secret-tool".into());
        Self {
            program: (!program.is_empty()).then_some(program),
        }
    }

    pub fn is_enabled(&self) -> bool {
        self.program.is_some()
    }

    /// The passphrase saved for this key, right or wrong. A keyring that
    /// fails is left alone from then on: the dialog asks instead.
    pub fn lookup(&mut self, key: &Key) -> Option<Zeroizing<Vec<u8>>> {
        match self.try_lookup(key) {
            Ok(found) => found.filter(|secret| !secret.is_empty()),
            Err(e) => {
                self.fail("look up", &e);
                None
            }
        }
    }

    pub fn store(&mut self, key: &Key, secret: &[u8]) {
        if let Err(e) = self.try_store(key, secret) {
            self.fail("save", &e);
        }
    }

    fn try_lookup(&self, key: &Key) -> io::Result<Option<Zeroizing<Vec<u8>>>> {
        let mut child = self
            .command("lookup")?
            .args(["xdg:schema", SCHEMA, "unique", &key.attribute()])
            .stdin(Stdio::null())
            .stdout(Stdio::piped())
            .spawn()?;
        let secret = match child.stdout.take() {
            Some(mut out) => read_secret(&mut out),
            None => Err(io::Error::other("no output")),
        };
        // The pipe is closed by now, so a child still writing can't hang this.
        let found = finish(child)?;
        let secret = secret?;
        Ok(found.then_some(secret))
    }

    fn try_store(&self, key: &Key, secret: &[u8]) -> io::Result<()> {
        if secret.len() > MAX_SECRET_BYTES {
            return Err(io::Error::other("passphrase too long"));
        }
        let mut child = self
            .command("store")?
            .arg(format!(
                "--label=Unlock password for: {}",
                key.path.display()
            ))
            .args(["--collection=default", "xdg:schema", SCHEMA])
            .args(["unique", &key.attribute()])
            .stdin(Stdio::piped())
            .stdout(Stdio::null())
            .spawn()?;
        // Dropping the pipe right away ends the child's input.
        let written = match child.stdin.take() {
            Some(mut input) => input.write_all(secret),
            None => Err(io::Error::other("no input")),
        };
        if !finish(child)? {
            return Err(io::Error::other("secret-tool failed"));
        }
        written
    }

    fn command(&self, action: &str) -> io::Result<Command> {
        let program = self
            .program
            .as_ref()
            .ok_or_else(|| io::Error::other("the keyring is off"))?;
        let mut command = Command::new(program);
        command.arg(action).stderr(Stdio::piped());
        Ok(command)
    }

    fn fail(&mut self, what: &str, err: &io::Error) {
        eprintln!("omaskpass: couldn't {what} the passphrase in the keyring: {err}");
        self.program = None;
    }
}

/// Reads into a fixed, zeroized buffer: no reallocation, no stray copies.
fn read_secret(out: &mut impl Read) -> io::Result<Zeroizing<Vec<u8>>> {
    let mut buf = Zeroizing::new(vec![0u8; MAX_SECRET_BYTES + 1]);
    let mut len = 0;
    while len < buf.len() {
        match out.read(&mut buf[len..]) {
            Ok(0) => {
                buf.truncate(len);
                return Ok(buf);
            }
            Ok(n) => len += n,
            Err(e) if e.kind() == io::ErrorKind::Interrupted => {}
            Err(e) => return Err(e),
        }
    }
    Err(io::Error::other("saved passphrase too long"))
}

/// Waits for secret-tool. It exits with 1 both when nothing matches and when
/// the keyring fails, but explains itself only in the second case.
fn finish(mut child: Child) -> io::Result<bool> {
    let mut complaint = Vec::new();
    if let Some(err) = child.stderr.take() {
        let _ = err.take(MAX_STDERR_BYTES).read_to_end(&mut complaint);
    }
    let status = child.wait()?;
    if status.success() {
        return Ok(true);
    }
    let complaint = sanitize_prompt(&String::from_utf8_lossy(&complaint));
    match complaint.lines().next() {
        None if status.code() == Some(1) => Ok(false),
        None => Err(io::Error::other(format!("secret-tool: {status}"))),
        Some(line) => Err(io::Error::other(line.to_string())),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::path::Path;

    fn split(prompt: &str) -> Option<(String, bool)> {
        let (path, retry) = split_prompt(prompt.as_bytes())?;
        Some((String::from_utf8(path.to_vec()).unwrap(), retry))
    }

    #[test]
    fn finds_the_key_in_openssh_prompts() {
        for (prompt, path, retry) in [
            ("Enter passphrase for key '/k/id': ", "/k/id", false),
            ("Enter passphrase for key '/k/it's': ", "/k/it's", false),
            ("Enter passphrase for \"/k/a \"b\"\": ", "/k/a \"b\"", false),
            ("Enter passphrase for /k/id: ", "/k/id", false),
            ("Enter passphrase for /k/a:b: ", "/k/a:b", false),
            (
                "Enter passphrase for /k/id (will confirm each use): ",
                "/k/id",
                false,
            ),
            ("Bad passphrase, try again for /k/id: ", "/k/id", true),
            (
                "Bad passphrase, try again for /k/id (will confirm each use): ",
                "/k/id",
                true,
            ),
        ] {
            assert_eq!(split(prompt), Some((path.into(), retry)), "{prompt:?}");
        }
    }

    #[test]
    fn other_prompts_are_about_no_key() {
        for prompt in [
            "",
            ":",
            "Enter PIN for ED25519-SK key /k/id: ",
            "Enter PIN for 'token': ",
            "Enter PIN for authenticator: ",
            "Enter passphrase for PKCS#11: ",
            "Enter passphrase: ",
            "Enter old passphrase: ",
            "Enter new passphrase (empty for no passphrase): ",
            "Enter passphrase for \"/k/id\" (empty for no passphrase): ",
            "Enter same passphrase again: ",
            "Enter lock password: ",
            "u@host's password: ",
            "(u@host) Enter passphrase for key '/k/id': ",
            "(u@host) Password: ",
            "Password for 'https://u@host': ",
            " Enter passphrase for /k/id: ",
            "Enter passphrase for key '/k/id'",
            "Enter passphrase for key '/k/id: ",
        ] {
            assert_eq!(split(prompt), None, "{prompt:?}");
        }
    }

    #[test]
    fn a_path_ssh_may_have_cut_is_not_trusted() {
        let prompt = |n| format!("Enter passphrase for key '{}': ", "x".repeat(n));
        assert!(split(&prompt(SSH_PATH_BYTES - 1)).is_some());
        assert_eq!(split(&prompt(SSH_PATH_BYTES)), None);
    }

    #[test]
    fn only_a_key_file_that_is_there_counts() {
        let dir = tempfile::tempdir().unwrap();
        let ask = |path: &Path| {
            let mut prompt = OsString::from("Enter passphrase for ");
            prompt.push(path);
            prompt.push(": ");
            Key::from_prompt(&prompt)
        };
        let file = dir.path().join("id");
        assert_eq!(ask(&file), None);
        std::fs::write(&file, "").unwrap();
        let key = ask(&file).unwrap();
        assert_eq!(key.attribute(), format!("ssh-store:{}", file.display()));
        assert_eq!(ask(dir.path()), None, "a directory");
        for name in [&b"caf\xE9"[..], b"a\nb"] {
            let odd = dir.path().join(OsStr::from_bytes(name));
            std::fs::write(&odd, "").unwrap();
            assert_eq!(ask(&odd), None, "{odd:?}");
        }
    }

    #[test]
    fn a_relative_path_is_made_absolute() {
        let key = Key::from_prompt(OsStr::new("Enter passphrase for key 'Cargo.toml': ")).unwrap();
        assert_eq!(key.path, env::current_dir().unwrap().join("Cargo.toml"));
    }

    #[test]
    fn what_is_relayed_is_exact_and_bounded() {
        let mut out = Vec::new();
        relay(&mut &b"s\xC3\xA9 %\n"[..], &mut out).unwrap();
        assert_eq!(out, b"s\xC3\xA9 %\n");
        let long = vec![b'x'; MAX_SECRET_BYTES + 1];
        assert!(relay(&mut &long[..], &mut Vec::new()).is_err());
    }
}
