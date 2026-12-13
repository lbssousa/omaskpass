//! Parsing the dialog's reply: any bytes must yield an outcome or an
//! error, never a panic, and only an "ok" reply may produce one that lets
//! ssh proceed.

#![no_main]

use libfuzzer_sys::fuzz_target;
use omaskpass::request::Mode;
use omaskpass::shell::{MAX_RESPONSE_BYTES, Outcome, parse_response, read_response_line};

fuzz_target!(|data: &[u8]| {
    let mut buf = vec![0u8; MAX_RESPONSE_BYTES];
    let Ok(Some(end)) = read_response_line(&mut &data[..], &mut buf) else {
        return;
    };
    assert!(end <= MAX_RESPONSE_BYTES);
    assert!(!buf[..end].contains(&b'\n'), "a response is one line");

    let granting_text = String::from_utf8_lossy(&buf[..end]).contains("\"ok\"");
    for mode in [Mode::Passphrase, Mode::Confirm, Mode::Notify, Mode::Text] {
        let Ok(outcome) = parse_response(mode, &buf[..end]) else {
            continue;
        };
        match outcome {
            Outcome::Passphrase { secret: pw, save } => {
                assert!(
                    matches!(mode, Mode::Passphrase | Mode::Text),
                    "only a passphrase prompt or a question prints"
                );
                assert!(granting_text, "a grant needs an \"ok\" result");
                assert!(!save || mode == Mode::Passphrase, "answers are never saved");
                // Percent-decoding only ever shrinks its input.
                assert!(pw.len() <= end);
            }
            Outcome::Accepted => {
                assert!(matches!(mode, Mode::Confirm | Mode::Notify));
                assert!(granting_text, "a grant needs an \"ok\" result");
            }
            Outcome::Rejected(Some(reason)) => assert!(!reason.text().is_empty()),
            Outcome::Rejected(None) => {}
        }
    }
});
