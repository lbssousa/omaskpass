.pragma library
// What the dialog reads out of OpenSSH's prompts. Every card has the
// polkit agent's anatomy: a title pill over a one-row card. The pill's
// heading says what is being asked for, translated, and the lines under it,
// dimmer, name what it's about in OpenSSH's own words (a key's path, a
// host, a fingerprint):
//
//   "Enter passphrase for key '/k/id': "  -> Unlock SSH key / /k/id
//   "Enter PIN for ED25519-SK key /k/sk: " -> Unlock security key / ED25519-SK key /k/sk
//   "Enter PIN and confirm user presence for ED25519-SK key SHA256:x: " (ssh-agent)
//                                          -> Unlock security key / ED25519-SK key SHA256:x
//   "Confirm user presence for key ED25519-SK SHA256:x"
//                                          -> Use security key / ED25519-SK SHA256:x
//
// Only prompts OpenSSH writes from its own fixed text get a translated
// heading. Anything else (a server's keyboard-interactive prompts,
// ssh-keygen's, a prompt from another program) keeps its own words: its
// first line heads the pill and the others follow.
//
// Git's HTTPS username prompt, "Username for 'https://host': ", isn't
// OpenSSH's and keeps its own words too, but is typed visibly.
//
// Prompts reach the dialog sanitized by the binary and are shown as plain
// text; this only reads them. The binary tells yes/no questions and Git's
// username prompt apart (mode "text"); src/request.rs and src/keyring.rs
// read the same prompts.

// Runs of white space, newlines included, as one space.
function singleLine(text) {
  return String(text || "").replace(/\s+/g, " ").trim()
}

// The prompt's lines, each on one line, without the empty ones.
function lines(prompt) {
  return String(prompt || "").split("\n").map(singleLine).filter(function(line) { return line !== "" })
}

// A line without the colon that ends a prompt.
function withoutColon(line) {
  return line.replace(/\s*:$/, "")
}

// A key's path as OpenSSH quotes it: 'path', "path" or bare.
function unquoted(text) {
  var m = /^'(.*)'$/.exec(text) || /^"(.*)"$/.exec(text)
  return m ? m[1] : text
}

// The questions OpenSSH asks on their own, again after an answer it didn't
// take, and for UpdateHostKeys=ask (src/request.rs QUESTIONS).
var RETRY_QUESTIONS = [
  "Please type 'yes', 'no' or the fingerprint:",
  "Please type 'yes' or 'no':"
]
var UPDATE_QUESTION = "Accept updated hostkeys? (yes/no):"

// Keyboard-interactive prompts carry the server's "(user@host) " in front:
// what follows is the server's text, never OpenSSH's.
function fromServer(line) {
  return /^\([^()\s]*@[^()\s]*\) /.test(line)
}

// The prompt in its own words: the first line heads, the others follow.
function ownWords(kind, all) {
  return {
    kind: kind,
    headingKey: "",
    heading: all.length > 0 ? withoutColon(all[0]) : "",
    details: all.slice(1),
    retry: false
  }
}

function translated(kind, key, heading, details, retry) {
  return { kind: kind, headingKey: key, heading: heading, details: details, retry: !!retry }
}

// ssh-keygen's other passphrase prompts, as lines() leaves them.
var NEW_PASSPHRASES = ["Enter old passphrase:", "Enter same passphrase again:"]

// Password prompts of other kinds, as lines() leaves them: ssh's when the
// server asks to change the password, ssh-add's lock password (asked
// twice: "Again:"), the binary's fallback with no prompt, Git's over
// HTTPS, and a keyboard-interactive server's plain "Password:".
var OTHER_PASSWORDS = [
  /^Enter [^\s@']+@[^\s']+'s (old|new) password:$/,
  /^Retype [^\s@']+@[^\s']+'s new password:$/,
  /^Enter lock password:$/,
  /^Again:$/,
  /^Enter password:$/,
  /^Password( for '.+')?:$/,
  /^\([^()\s]*@[^()\s]*\) Password:$/i
]

// A passphrase, PIN or password prompt, or something unknown to type.
function secretPrompt(all) {
  if (all.length !== 1) return ownWords("unknown", all)
  var line = all[0]
  var m
  // ssh-keygen setting or changing a key's passphrase isn't unlocking
  // anything: its own words, over a passphrase field.
  if (/\(empty for no passphrase\)/.test(line) || NEW_PASSPHRASES.indexOf(line) !== -1)
    return ownWords("passphrase", all)
  // Passwords that aren't a login: changing one, locking ssh-agent, Git's
  // and a server's. Their own words, over a password field.
  if (OTHER_PASSWORDS.some(function(re) { return re.test(line) }))
    return ownWords("password", all)
  if ((m = /^(Enter passphrase for|Bad passphrase, try again for) (.+?)\s*:$/.exec(line))) {
    var subject = m[2].replace(/ \(will confirm each use\)$/, "")
    subject = unquoted(subject.replace(/^key /, ""))
    return translated("passphrase", "askpass.unlockKey", "Unlock SSH key", [subject], m[1] !== "Enter passphrase for")
  }
  if (/^Enter passphrase\s*:$/.test(line))
    return translated("passphrase", "askpass.unlockKey", "Unlock SSH key", [], false)
  // ssh-agent asks for a verify-required key's PIN and its touch at once.
  if ((m = /^Enter PIN (and confirm user presence )?for (.+?)\s*:$/.exec(line))) {
    var pin = translated("pin", "askpass.unlockSecurityKey", "Unlock security key", [unquoted(m[2])], false)
    // The touch comes after the PIN, and OpenSSH asks nothing more for it.
    pin.touchAfter = !!m[1]
    return pin
  }
  if ((m = /^([^\s@']+@[^\s']+)'s password\s*:$/.exec(line)))
    return translated("password", "askpass.sshLogin", "Log in over SSH", [m[1]], false)
  return ownWords("unknown", all)
}

// Git's prompt for an HTTPS username (src/request.rs is_username_prompt).
function isUsername(all) {
  return all.length === 1 && (all[0] === "Username:" || /^Username for '.+':$/.test(all[0]))
}

// One of OpenSSH's yes/no questions: its last line is the question, and
// the lines above it name the host and its key. Or Git's username prompt.
function question(all) {
  if (isUsername(all)) return ownWords("username", all)
  if (all.length === 0) return translated("question", "askpass.verifyHostKey", "Verify host key", [], false)
  var last = all[all.length - 1]
  var above = all.slice(0, -1)
  if (above.length > 0 && fromServer(above[0])) return ownWords("question", all)
  var fingerprint = /fingerprint/.test(last)
  var r = last === UPDATE_QUESTION
    ? translated("question", "askpass.acceptHostKeys", "Accept updated host keys", above, false)
    : translated("question", "askpass.verifyHostKey", "Verify host key", above, RETRY_QUESTIONS.indexOf(last) !== -1)
  r.fingerprint = fingerprint
  return r
}

// ssh-agent's question for a key added with ssh-add -c:
// "Allow use of key <path>?\nKey fingerprint <fp>." and maybe more lines.
function confirmation(all) {
  var m = all.length > 0 ? /^Allow use of key (.+)\?$/.exec(all[0]) : null
  if (!m) return ownWords("confirm", all)
  return translated("confirm", "askpass.allowKey", "Allow use of SSH key?", [m[1]].concat(all.slice(1)), false)
}

// OpenSSH's notifier for FIDO keys: "Confirm user presence for key …".
function notification(all) {
  var m = all.length > 0 ? /^Confirm user presence for key (.+)$/.exec(all[0]) : null
  if (!m) return ownWords("notify", all)
  return translated("touch", "askpass.useSecurityKey", "Use security key", [m[1]].concat(all.slice(1)), false)
}

// What a request asks for: { kind, headingKey, heading, details, retry },
// for a question, fingerprint (whether it takes one), and for a PIN,
// touchAfter (the key waits for its touch once the PIN is in). kind is
// passphrase, pin, password or unknown (typed in secret), question or
// username (typed visibly), confirm, touch or notify. heading is the English fallback for
// headingKey, or the prompt's own words when headingKey is "".
function classify(mode, prompt) {
  var all = lines(prompt)
  switch (String(mode)) {
  case "text": return question(all)
  case "confirm": return confirmation(all)
  case "notify": return notification(all)
  default: return secretPrompt(all)
  }
}

// A FIDO user presence notification, which the dialog shows as the polkit
// agent's security key square.
function isTouch(mode, prompt) {
  return classify(mode, prompt).kind === "touch"
}
