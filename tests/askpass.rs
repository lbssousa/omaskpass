//! Runs the real binary against a fake dialog plugin on a throwaway socket.

use std::io::{BufRead, BufReader, Read, Write};
use std::os::unix::ffi::OsStrExt;
use std::os::unix::net::UnixListener;
use std::os::unix::process::ExitStatusExt;
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Output, Stdio};
use std::sync::mpsc;
use std::thread;
use std::time::{Duration, Instant};

const BIN: &str = env!("CARGO_BIN_EXE_omaskpass");

/// What the fake dialog does with the next request.
enum Answer {
    /// Replies with this line (a newline is added) and closes, like the plugin.
    Line(String),
    /// Writes these bytes as they are and closes.
    Raw(Vec<u8>),
    /// Reads the request, then closes without answering.
    Close,
    /// Reads the request and keeps the connection open until the client goes.
    Hang,
}

struct FakeDialog {
    socket: PathBuf,
    requests: mpsc::Receiver<serde_json::Value>,
    /// Receives () once the client has closed its end after a `Hang`.
    released: mpsc::Receiver<()>,
    _dir: tempfile::TempDir,
}

fn fake_dialog(answer: Answer) -> FakeDialog {
    let dir = tempfile::tempdir().unwrap();
    let socket = dir.path().join("dialog.sock");
    let listener = UnixListener::bind(&socket).unwrap();
    let (tx, requests) = mpsc::channel();
    let (released_tx, released) = mpsc::channel();
    thread::spawn(move || {
        let Ok((mut stream, _)) = listener.accept() else {
            return;
        };
        let mut line = String::new();
        BufReader::new(stream.try_clone().unwrap())
            .read_line(&mut line)
            .unwrap();
        let _ = tx.send(serde_json::from_str(&line).unwrap_or(serde_json::Value::Null));
        match answer {
            Answer::Line(l) => {
                let _ = stream.write_all(format!("{l}\n").as_bytes());
            }
            Answer::Raw(bytes) => {
                let _ = stream.write_all(&bytes);
            }
            Answer::Close => {}
            Answer::Hang => {
                let mut sink = [0u8; 16];
                while matches!(stream.read(&mut sink), Ok(n) if n > 0) {}
                let _ = released_tx.send(());
            }
        }
    });
    FakeDialog {
        socket,
        requests,
        released,
        _dir: dir,
    }
}

fn command(socket: &PathBuf, hint: Option<&str>) -> Command {
    let mut cmd = Command::new(BIN);
    // Never the real secret-tool: tests must not touch the user's keyring.
    cmd.env("OMASKPASS_SOCKET", socket)
        .env("OMASKPASS_SECRET_TOOL", "/nonexistent/secret-tool")
        .env_remove("SSH_ASKPASS_PROMPT")
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped());
    if let Some(hint) = hint {
        cmd.env("SSH_ASKPASS_PROMPT", hint);
    }
    cmd
}

fn run(dialog: &FakeDialog, hint: Option<&str>, prompt: &str) -> Output {
    command(&dialog.socket, hint).arg(prompt).output().unwrap()
}

fn request(dialog: &FakeDialog) -> serde_json::Value {
    dialog
        .requests
        .recv_timeout(Duration::from_secs(5))
        .unwrap()
}

fn encode(pw: &str) -> String {
    pw.bytes().fold(String::new(), |mut out, b| {
        if b.is_ascii_alphanumeric() || b"-_.!~*'()".contains(&b) {
            out.push(b as char);
        } else {
            out.push_str(&format!("%{b:02X}"));
        }
        out
    })
}

fn wait_for(child: &mut Child, limit: Duration) -> Option<std::process::ExitStatus> {
    let deadline = Instant::now() + limit;
    while Instant::now() < deadline {
        if let Some(status) = child.try_wait().unwrap() {
            return Some(status);
        }
        thread::sleep(Duration::from_millis(20));
    }
    None
}

fn kill_with(child: &Child, signal: &str) {
    let status = Command::new("kill")
        .args([&format!("-{signal}"), &child.id().to_string()])
        .status()
        .unwrap();
    assert!(status.success());
}

#[test]
fn passphrase_goes_to_stdout_exactly() {
    for pw in [
        "123456",
        "a%b\"c\\d\ne",
        "sénha çom acentos",
        "🔑🗝️",
        "%25%",
        " ",
    ] {
        let dialog = fake_dialog(Answer::Line(format!(
            r#"{{"result":"ok","password":"{}"}}"#,
            encode(pw)
        )));
        let out = run(&dialog, None, "Enter PIN for ED25519-SK key /k:");
        assert!(out.status.success(), "{pw:?}");
        assert_eq!(out.stdout, pw.as_bytes(), "{pw:?}");
        assert!(out.stderr.is_empty());
    }
}

#[test]
fn passphrase_request_carries_version_mode_and_prompt() {
    let dialog = fake_dialog(Answer::Line(r#"{"result":"cancel"}"#.into()));
    run(&dialog, None, "Enter passphrase for key '/k':");
    let r = request(&dialog);
    assert_eq!(r["v"], 3);
    assert_eq!(r["mode"], "passphrase");
    assert_eq!(r["prompt"], "Enter passphrase for key '/k':");
}

const HOST_KEY_PROMPT: &str = "The authenticity of host 'h (192.0.2.1)' can't be established.\n\
    ED25519 key fingerprint is: SHA256:abc.\n\
    Are you sure you want to continue connecting (yes/no/[fingerprint])? ";

#[test]
fn host_key_questions_are_asked_as_text_and_answered_on_stdout() {
    for answer in ["yes", "no", "SHA256:abc"] {
        let dialog = fake_dialog(Answer::Line(format!(
            r#"{{"result":"ok","password":"{}"}}"#,
            encode(answer)
        )));
        let out = run(&dialog, None, HOST_KEY_PROMPT);
        assert!(out.status.success(), "{answer:?}");
        assert_eq!(out.stdout, answer.as_bytes(), "{answer:?}");
        let r = request(&dialog);
        assert_eq!(r["mode"], "text");
        assert_eq!(r["prompt"], HOST_KEY_PROMPT.trim_end());
    }
}

#[test]
fn a_host_key_question_survives_a_long_list_of_other_names() {
    let others = (1..=8)
        .map(|n| format!("    ~/.ssh/known_hosts:{n}: other{n}"))
        .collect::<Vec<_>>()
        .join("\n");
    let prompt = format!(
        "The authenticity of host 'h (192.0.2.1)' can't be established.\n\
         ED25519 key fingerprint is: SHA256:abc.\n\
         This host key is known by the following other names/addresses:\n\
         {others}\n    (4 additional names omitted)\n\
         Are you sure you want to continue connecting (yes/no/[fingerprint])? "
    );
    let dialog = fake_dialog(Answer::Line(r#"{"result":"cancel"}"#.into()));
    let out = run(&dialog, None, &prompt);
    assert_eq!(out.status.code(), Some(1));
    let r = request(&dialog);
    assert_eq!(r["mode"], "text");
    assert!(
        r["prompt"]
            .as_str()
            .unwrap()
            .ends_with("\nAre you sure you want to continue connecting (yes/no/[fingerprint])?")
    );
}

#[test]
fn gits_username_prompt_is_asked_as_text_and_answered_on_stdout() {
    let dialog = fake_dialog(Answer::Line(format!(
        r#"{{"result":"ok","password":"{}"}}"#,
        encode("me")
    )));
    let out = run(&dialog, None, "Username for 'https://github.com': ");
    assert!(out.status.success());
    assert_eq!(out.stdout, b"me");
    let r = request(&dialog);
    assert_eq!(r["mode"], "text");
    assert_eq!(r["prompt"], "Username for 'https://github.com':");
}

#[test]
fn gits_password_prompt_stays_secret() {
    let dialog = fake_dialog(Answer::Line(r#"{"result":"cancel"}"#.into()));
    run(&dialog, None, "Password for 'https://me@github.com': ");
    assert_eq!(request(&dialog)["mode"], "passphrase");
}

#[test]
fn a_question_in_a_key_path_does_not_reveal_the_passphrase() {
    let dialog = fake_dialog(Answer::Line(r#"{"result":"cancel"}"#.into()));
    run(
        &dialog,
        None,
        "Enter passphrase for /k\nPlease type 'yes' or 'no': ",
    );
    assert_eq!(request(&dialog)["mode"], "passphrase");
}

#[test]
fn missing_prompt_argument_gets_a_default() {
    let dialog = fake_dialog(Answer::Line(r#"{"result":"cancel"}"#.into()));
    let out = command(&dialog.socket, None).output().unwrap();
    assert_eq!(out.status.code(), Some(1));
    assert_eq!(request(&dialog)["prompt"], "Enter password:");
}

#[test]
fn cancel_is_a_failure_with_no_output() {
    let dialog = fake_dialog(Answer::Line(r#"{"result":"cancel"}"#.into()));
    let out = run(&dialog, None, "p");
    assert_eq!(out.status.code(), Some(1));
    assert!(out.stdout.is_empty());
}

#[test]
fn confirm_allow_exits_zero_and_prints_nothing() {
    let dialog = fake_dialog(Answer::Line(r#"{"result":"ok"}"#.into()));
    let out = run(&dialog, Some("confirm"), "Allow use of key k?");
    assert!(out.status.success());
    assert!(out.stdout.is_empty(), "nothing on stdout in confirm mode");
    assert_eq!(request(&dialog)["mode"], "confirm");
}

#[test]
fn confirm_never_prints_a_password_even_if_sent() {
    let dialog = fake_dialog(Answer::Line(r#"{"result":"ok","password":"x"}"#.into()));
    let out = run(&dialog, Some("confirm"), "Allow?");
    assert!(out.status.success());
    assert!(out.stdout.is_empty());
}

#[test]
fn confirm_denies_on_everything_but_ok() {
    for reply in [
        r#"{"result":"cancel"}"#,
        r#"{"result":"busy"}"#,
        r#"{"result":"error","message":"boom"}"#,
        r#"{"result":"OK"}"#,
        r#"{"result":"ok""#,
        "garbage",
        "",
    ] {
        let dialog = fake_dialog(Answer::Line(reply.into()));
        let out = run(&dialog, Some("confirm"), "Allow?");
        assert_eq!(out.status.code(), Some(1), "{reply:?}");
        assert!(out.stdout.is_empty(), "{reply:?}");
    }
}

#[test]
fn confirm_denies_when_the_dialog_goes_away() {
    for answer in [Answer::Close, Answer::Raw(Vec::new())] {
        let dialog = fake_dialog(answer);
        let out = run(&dialog, Some("confirm"), "Allow?");
        assert_eq!(out.status.code(), Some(1));
    }
}

#[test]
fn confirm_denies_when_there_is_no_dialog() {
    let dir = tempfile::tempdir().unwrap();
    let socket = dir.path().join("nothing.sock");
    let out = command(&socket, Some("confirm"))
        .arg("Allow?")
        .output()
        .unwrap();
    assert_eq!(out.status.code(), Some(1));
    assert!(out.stdout.is_empty());
    assert!(String::from_utf8_lossy(&out.stderr).contains("could not connect"));
}

#[test]
fn notify_without_a_dialog_exits_quietly() {
    let dir = tempfile::tempdir().unwrap();
    let socket = dir.path().join("nothing.sock");
    let out = command(&socket, Some("none"))
        .arg("Confirm user presence")
        .output()
        .unwrap();
    assert_eq!(out.status.code(), Some(1));
    assert!(out.stdout.is_empty());
    assert!(
        out.stderr.is_empty(),
        "a missing dialog must not spam ssh's stderr"
    );
}

#[test]
fn notify_stays_open_until_killed_and_then_closes_the_connection() {
    let dialog = fake_dialog(Answer::Hang);
    let mut child = command(&dialog.socket, Some("none"))
        .arg("Confirm user presence for key ED25519-SK SHA256:x")
        .spawn()
        .unwrap();
    let r = request(&dialog);
    assert_eq!(r["mode"], "notify");
    assert_eq!(
        wait_for(&mut child, Duration::from_millis(500)),
        None,
        "still waiting"
    );
    // What OpenSSH does once the key is touched.
    kill_with(&child, "TERM");
    let status = wait_for(&mut child, Duration::from_secs(5)).expect("exits on SIGTERM");
    assert_eq!(status.signal(), Some(15));
    dialog
        .released
        .recv_timeout(Duration::from_secs(5))
        .expect("the dialog sees the connection close");
}

#[test]
fn notify_exits_when_the_user_dismisses_it() {
    let dialog = fake_dialog(Answer::Line(r#"{"result":"cancel"}"#.into()));
    let out = run(&dialog, Some("none"), "Some notice");
    assert_eq!(out.status.code(), Some(1));
    assert!(out.stdout.is_empty());
}

#[test]
fn a_hint_wins_over_a_question_in_the_prompt() {
    let dialog = fake_dialog(Answer::Line(r#"{"result":"ok","password":"x"}"#.into()));
    let out = run(&dialog, Some("confirm"), HOST_KEY_PROMPT);
    assert!(out.stdout.is_empty());
    assert_eq!(request(&dialog)["mode"], "confirm");
}

#[test]
fn unknown_prompt_hints_ask_for_a_passphrase() {
    for hint in ["", "CONFIRM", "None", "sure"] {
        let dialog = fake_dialog(Answer::Line(r#"{"result":"ok","password":"pw"}"#.into()));
        let out = run(&dialog, Some(hint), "p");
        assert_eq!(out.stdout, b"pw", "{hint:?}");
        assert_eq!(request(&dialog)["mode"], "passphrase", "{hint:?}");
    }
}

#[test]
fn prompt_is_cleaned_before_it_reaches_the_dialog() {
    let dialog = fake_dialog(Answer::Line(r#"{"result":"cancel"}"#.into()));
    run(
        &dialog,
        Some("confirm"),
        "Allow use of key evil\u{202E}k?\r\n\u{1b}[2J\n\n\n\nKey fingerprint SHA256:x.",
    );
    assert_eq!(
        request(&dialog)["prompt"],
        "Allow use of key evilk?\n[2J\nKey fingerprint SHA256:x."
    );
}

#[test]
fn long_prompts_are_cut() {
    let dialog = fake_dialog(Answer::Line(r#"{"result":"cancel"}"#.into()));
    run(&dialog, None, &"x".repeat(100_000));
    assert_eq!(request(&dialog)["prompt"].as_str().unwrap().len(), 2000);
}

#[test]
fn a_prompt_that_is_not_utf8_does_not_crash_the_binary() {
    let dialog = fake_dialog(Answer::Line(r#"{"result":"cancel"}"#.into()));
    let out = command(&dialog.socket, None)
        .arg(std::ffi::OsStr::from_bytes(
            b"Enter passphrase for key (caf\xE9):",
        ))
        .output()
        .unwrap();
    assert_eq!(out.status.code(), Some(1), "an error exit, not an abort");
    assert!(request(&dialog)["prompt"].as_str().unwrap().contains("caf"));
}

#[test]
fn oversized_responses_are_refused() {
    let dialog = fake_dialog(Answer::Raw(vec![b'x'; 200_000]));
    let out = run(&dialog, None, "p");
    assert_eq!(out.status.code(), Some(1));
    assert!(out.stdout.is_empty());
    assert!(String::from_utf8_lossy(&out.stderr).contains("too long"));
}

#[test]
fn passphrase_is_refused_when_it_is_json_escaped() {
    let dialog = fake_dialog(Answer::Line(r#"{"result":"ok","password":"a\"b"}"#.into()));
    let out = run(&dialog, None, "p");
    assert_eq!(out.status.code(), Some(1));
    assert!(
        out.stdout.is_empty(),
        "nothing is printed for a refused reply"
    );
}

#[test]
fn passphrase_mode_never_succeeds_without_a_password() {
    let dialog = fake_dialog(Answer::Line(r#"{"result":"ok"}"#.into()));
    let out = run(&dialog, None, "p");
    assert_eq!(out.status.code(), Some(1));
    assert!(out.stdout.is_empty());
}

#[test]
fn what_the_dialog_says_is_never_echoed_to_stderr() {
    let dialog = fake_dialog(Answer::Line(
        "{\"result\":\"error\",\"message\":\"bad \\u001b[31m request\"}".into(),
    ));
    let out = run(&dialog, None, "p");
    assert_eq!(out.status.code(), Some(1));
    let err = String::from_utf8_lossy(&out.stderr);
    assert!(err.contains("the dialog reported an error"), "{err:?}");
    assert!(!err.contains("bad") && !err.contains('\u{1b}'), "{err:?}");
}

#[test]
fn a_busy_dialog_is_explained() {
    let dialog = fake_dialog(Answer::Line(r#"{"result":"busy"}"#.into()));
    let out = run(&dialog, Some("confirm"), "Allow?");
    assert_eq!(out.status.code(), Some(1));
    assert!(String::from_utf8_lossy(&out.stderr).contains("already open"));
}

#[test]
fn the_process_is_not_dumpable() {
    // A non-dumpable process hides /proc/<pid>/mem from other processes
    // of the same user (root with CAP_SYS_PTRACE can still read it).
    if nix::unistd::geteuid().is_root() {
        return;
    }
    let dialog = fake_dialog(Answer::Hang);
    let mut child = command(&dialog.socket, Some("none"))
        .arg("x")
        .spawn()
        .unwrap();
    request(&dialog);
    let mem = std::fs::File::open(format!("/proc/{}/mem", child.id()));
    kill_with(&child, "KILL");
    let _ = child.wait();
    assert!(mem.is_err(), "the process's memory must not be readable");
}

/// A throwaway key with a passphrase, and a fake secret-tool that logs its
/// arguments, one call per line, keeps what it's given to store, and runs
/// `body` (shell) to answer.
struct FakeKeyring {
    dir: tempfile::TempDir,
}

const SECRET: &str = "sé %cret";
const SAVE_REPLY: &str = r#"{"result":"ok","password":"s%C3%A9%20%25cret","save":true}"#;
const FOUND: &str = r#"[ "$1" = lookup ] && printf 's\303\251 %%cret'; exit 0"#;
const STALE: &str = r#"[ "$1" = lookup ] && printf old; exit 0"#;
const NOT_FOUND: &str = r#"[ "$1" = store ]"#;
const BROKEN: &str = "echo 'secret-tool: Cannot autolaunch D-Bus' >&2; exit 1";

fn fake_keyring(body: &str) -> FakeKeyring {
    let dir = tempfile::tempdir().unwrap();
    let made = Command::new("ssh-keygen")
        .args(["-q", "-t", "ed25519", "-a", "1", "-N", SECRET, "-f"])
        .arg(dir.path().join("id"))
        .status()
        .expect("ssh-keygen must be installed");
    assert!(made.success());
    let tool = dir.path().join("secret-tool");
    let home = dir.path().display();
    let script = format!(
        "#!/bin/sh\necho \"$*\" >> '{home}/calls'\n\
         [ \"$1\" = store ] && cat > '{home}/stored'\n{body}\n"
    );
    // Written by another process: a file this one has open for writing can be
    // inherited by a test forking at that moment, and then it can't run
    // ("text file busy").
    let mut writer = Command::new("/bin/sh")
        .args(["-c", "cat > \"$0\" && chmod 755 \"$0\""])
        .arg(&tool)
        .stdin(Stdio::piped())
        .spawn()
        .unwrap();
    let mut input = writer.stdin.take().unwrap();
    input.write_all(script.as_bytes()).unwrap();
    drop(input);
    assert!(writer.wait().unwrap().success());
    FakeKeyring { dir }
}

impl FakeKeyring {
    fn key(&self) -> String {
        self.dir.path().join("id").display().to_string()
    }

    fn command(&self, socket: &PathBuf) -> Command {
        let mut cmd = command(socket, None);
        cmd.env("OMASKPASS_SECRET_TOOL", self.dir.path().join("secret-tool"));
        cmd
    }

    fn ask(&self, dialog: &FakeDialog, prompt: &str) -> Output {
        self.command(&dialog.socket).arg(prompt).output().unwrap()
    }

    /// Asks the way ssh does.
    fn ssh(&self, dialog: &FakeDialog) -> Output {
        self.ask(
            dialog,
            &format!("Enter passphrase for key '{}': ", self.key()),
        )
    }

    fn lookup(&self) -> String {
        format!(
            "lookup xdg:schema org.freedesktop.Secret.Generic unique ssh-store:{}",
            self.key()
        )
    }

    fn store(&self) -> String {
        let key = self.key();
        format!(
            "store --label=Unlock password for: {key} --collection=default \
             xdg:schema org.freedesktop.Secret.Generic unique ssh-store:{key}"
        )
    }

    fn calls(&self) -> Vec<String> {
        std::fs::read_to_string(self.dir.path().join("calls"))
            .unwrap_or_default()
            .lines()
            .map(str::to_string)
            .collect()
    }

    fn stored(&self) -> Option<String> {
        std::fs::read_to_string(self.dir.path().join("stored")).ok()
    }
}

#[test]
fn a_saved_passphrase_answers_without_a_dialog() {
    let keyring = fake_keyring(FOUND);
    let no_dialog = keyring.dir.path().join("nothing.sock");
    for prompt in [
        format!("Enter passphrase for key '{}': ", keyring.key()),
        format!("Enter passphrase for {}: ", keyring.key()),
        format!("Enter passphrase for \"{}\": ", keyring.key()),
    ] {
        let out = keyring.command(&no_dialog).arg(&prompt).output().unwrap();
        assert!(out.status.success(), "{prompt}");
        assert_eq!(out.stdout, SECRET.as_bytes(), "{prompt}");
        assert!(out.stderr.is_empty(), "{prompt}");
    }
    assert_eq!(keyring.calls(), vec![keyring.lookup(); 3], "nothing saved");
}

#[test]
fn a_saved_passphrase_that_is_wrong_is_never_used() {
    let keyring = fake_keyring(STALE);
    let dialog = fake_dialog(Answer::Line(SAVE_REPLY.into()));
    let out = keyring.ssh(&dialog);
    assert_eq!(out.stdout, SECRET.as_bytes(), "the dialog's answer");
    assert_eq!(request(&dialog)["save"], true);
    assert_eq!(keyring.stored().as_deref(), Some(SECRET), "and replaced");
    let log = String::from_utf8(out.stderr).unwrap();
    assert!(log.contains("doesn't unlock") && !log.contains("old"));
}

#[test]
fn the_passphrase_is_saved_when_asked() {
    let keyring = fake_keyring(NOT_FOUND);
    let dialog = fake_dialog(Answer::Line(SAVE_REPLY.into()));
    let out = keyring.ssh(&dialog);
    assert!(out.status.success());
    assert_eq!(out.stdout, SECRET.as_bytes());
    assert!(out.stderr.is_empty());
    assert_eq!(request(&dialog)["save"], true);
    assert_eq!(keyring.calls(), [keyring.lookup(), keyring.store()]);
    assert_eq!(keyring.stored().as_deref(), Some(SECRET));
}

#[test]
fn it_is_not_saved_unless_asked() {
    for reply in [
        r#"{"result":"ok","password":"s%C3%A9%20%25cret"}"#,
        r#"{"result":"ok","password":"s%C3%A9%20%25cret","save":false}"#,
        r#"{"result":"cancel","save":true}"#,
    ] {
        let keyring = fake_keyring(NOT_FOUND);
        keyring.ssh(&fake_dialog(Answer::Line(reply.into())));
        assert_eq!(keyring.calls(), [keyring.lookup()], "{reply}");
    }
}

#[test]
fn a_wrong_passphrase_is_not_saved() {
    let keyring = fake_keyring(NOT_FOUND);
    let dialog = fake_dialog(Answer::Line(
        r#"{"result":"ok","password":"typo","save":true}"#.into(),
    ));
    let out = keyring.ssh(&dialog);
    assert!(out.status.success(), "ssh is the one to refuse it");
    assert_eq!(out.stdout, b"typo");
    assert_eq!(keyring.calls(), [keyring.lookup()]);
}

#[test]
fn ssh_add_asking_again_is_not_answered_by_the_keyring() {
    let keyring = fake_keyring(FOUND);
    let dialog = fake_dialog(Answer::Line(SAVE_REPLY.into()));
    keyring.ask(
        &dialog,
        &format!("Bad passphrase, try again for {}: ", keyring.key()),
    );
    assert_eq!(request(&dialog)["save"], true);
    assert_eq!(keyring.calls(), [keyring.store()]);
}

#[test]
fn nothing_but_a_key_passphrase_reaches_the_keyring() {
    let keyring = fake_keyring(FOUND);
    let key = keyring.key();
    for prompt in [
        format!("Enter PIN for ED25519-SK key {key}: "),
        format!("(u@host) Enter passphrase for key '{key}': "),
        format!("Enter passphrase for \"{key}\" (empty for no passphrase): "),
        format!("Enter passphrase for key '{key}.gone': "),
        "u@host's password: ".into(),
    ] {
        let dialog = fake_dialog(Answer::Line(SAVE_REPLY.into()));
        let out = keyring.ask(&dialog, &prompt);
        assert_eq!(out.stdout, SECRET.as_bytes(), "{prompt}");
        assert!(request(&dialog).get("save").is_none(), "{prompt}");
    }
    for hint in ["confirm", "none"] {
        let dialog = fake_dialog(Answer::Line(SAVE_REPLY.into()));
        let out = keyring
            .command(&dialog.socket)
            .env("SSH_ASKPASS_PROMPT", hint)
            .arg(format!("Enter passphrase for key '{key}': "))
            .output()
            .unwrap();
        assert!(out.stdout.is_empty(), "{hint}");
        assert!(request(&dialog).get("save").is_none(), "{hint}");
    }
    assert!(keyring.calls().is_empty());
}

#[test]
fn a_keyring_that_fails_or_is_off_leaves_the_dialog() {
    let broken = fake_keyring(BROKEN);
    let tool = broken.dir.path().join("secret-tool");
    for (tool, says) in [
        (tool.as_path(), "Cannot autolaunch D-Bus"),
        (Path::new("/nonexistent/secret-tool"), "in the keyring"),
        (Path::new(""), ""),
    ] {
        let dialog = fake_dialog(Answer::Line(SAVE_REPLY.into()));
        let out = broken
            .command(&dialog.socket)
            .env("OMASKPASS_SECRET_TOOL", tool)
            .arg(format!("Enter passphrase for key '{}': ", broken.key()))
            .output()
            .unwrap();
        assert!(out.status.success(), "{tool:?}");
        assert_eq!(out.stdout, SECRET.as_bytes(), "{tool:?}");
        assert!(request(&dialog).get("save").is_none(), "{tool:?}");
        let log = String::from_utf8(out.stderr).unwrap();
        assert!(log.contains(says), "{log}");
        assert_eq!(log.is_empty(), says.is_empty(), "{log}");
    }
    assert!(broken.stored().is_none());
}

#[test]
fn without_ssh_keygen_nothing_is_saved_or_used() {
    let keyring = fake_keyring(FOUND);
    let dialog = fake_dialog(Answer::Line(SAVE_REPLY.into()));
    let out = keyring
        .command(&dialog.socket)
        .env("OMASKPASS_SSH_KEYGEN", "/nonexistent/ssh-keygen")
        .arg(format!("Enter passphrase for key '{}': ", keyring.key()))
        .output()
        .unwrap();
    assert_eq!(out.stdout, SECRET.as_bytes());
    assert!(request(&dialog)["prompt"].is_string(), "it asked");
    assert!(keyring.stored().is_none());
}

/// The whole way: OpenSSH itself runs the binary, for a prompt of its own.
#[test]
fn openssh_gets_the_saved_passphrase() {
    let keyring = fake_keyring(FOUND);
    let out = Command::new("ssh-keygen")
        .env("OMASKPASS_SOCKET", keyring.dir.path().join("nothing.sock"))
        .env(
            "OMASKPASS_SECRET_TOOL",
            keyring.dir.path().join("secret-tool"),
        )
        .env("SSH_ASKPASS", BIN)
        .env("SSH_ASKPASS_REQUIRE", "force")
        .env_remove("SSH_ASKPASS_PROMPT")
        .stdin(Stdio::null())
        .args(["-y", "-f", &keyring.key()])
        .output()
        .unwrap();
    assert!(out.status.success());
    assert!(out.stdout.starts_with(b"ssh-ed25519 "));
    assert_eq!(keyring.calls(), [keyring.lookup()]);
}
