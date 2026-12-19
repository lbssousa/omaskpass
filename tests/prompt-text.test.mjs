// Unit tests for PromptText.js, what the dialog reads out of OpenSSH's
// prompts. Run with `node --test tests/prompt-text.test.mjs` (`just test` does).
import assert from "node:assert/strict"
import { readFileSync } from "node:fs"
import { test } from "node:test"

const source = readFileSync(new URL("../PromptText.js", import.meta.url), "utf8")
  .replace(/^\.pragma library$/m, "")
const PromptText = new Function(`${source}; return { classify, isTouch, singleLine }`)()

function pill(mode, prompt) {
  const r = PromptText.classify(mode, prompt)
  return { kind: r.kind, key: r.headingKey, heading: r.heading, details: r.details, retry: r.retry }
}

test("key passphrases name the key", () => {
  for (const [prompt, path] of [
    ["Enter passphrase for key '/k/id': ", "/k/id"],
    ["Enter passphrase for key '/k/it's': ", "/k/it's"],
    ["Enter passphrase for \"/k/a b\": ", "/k/a b"],
    ["Enter passphrase for /k/id: ", "/k/id"],
    ["Enter passphrase for /k/a:b: ", "/k/a:b"],
    ["Enter passphrase for /k/id (will confirm each use): ", "/k/id"],
    ["Enter passphrase for PKCS#11: ", "PKCS#11"],
  ]) {
    assert.deepEqual(pill("passphrase", prompt),
      { kind: "passphrase", key: "askpass.unlockKey", heading: "Unlock SSH key", details: [path], retry: false }, prompt)
  }
  assert.deepEqual(pill("passphrase", "Enter passphrase: ").details, [])
})

test("a passphrase asked again is a retry", () => {
  assert.deepEqual(pill("passphrase", "Bad passphrase, try again for /k/id: "),
    { kind: "passphrase", key: "askpass.unlockKey", heading: "Unlock SSH key", details: ["/k/id"], retry: true })
})

test("PINs name the key or token", () => {
  assert.deepEqual(pill("passphrase", "Enter PIN for ED25519-SK key /k/sk: "),
    { kind: "pin", key: "askpass.unlockSecurityKey", heading: "Unlock security key", details: ["ED25519-SK key /k/sk"], retry: false })
  assert.deepEqual(pill("passphrase", "Enter PIN for 'My token': ").details, ["My token"])
  // ssh-agent, for a verify-required key: the PIN and the touch at once.
  assert.deepEqual(pill("passphrase", "Enter PIN and confirm user presence for ED25519-SK key SHA256:abc: "),
    { kind: "pin", key: "askpass.unlockSecurityKey", heading: "Unlock security key", details: ["ED25519-SK key SHA256:abc"], retry: false })
  assert.equal(PromptText.classify("passphrase", "Enter PIN and confirm user presence for ED25519-SK key SHA256:abc: ").touchAfter, true)
  assert.equal(PromptText.classify("passphrase", "Enter PIN for ED25519-SK key /k/sk: ").touchAfter, false)
})

test("server passwords name the account", () => {
  assert.deepEqual(pill("passphrase", "me@example.com's password: "),
    { kind: "password", key: "askpass.sshLogin", heading: "Log in over SSH", details: ["me@example.com"], retry: false })
})

test("other prompts keep their own words", () => {
  for (const [prompt, heading, details] of [
    ["(me@host) Verification code: ", "(me@host) Verification code", []],
    ["(me@host) Enter passphrase for key '/k/id': ", "(me@host) Enter passphrase for key '/k/id'", []],
    ["Enter passphrase (empty for no passphrase): ", "Enter passphrase (empty for no passphrase)", []],
    ["Enter passphrase for \"/k/id\" (empty for no passphrase): ", "Enter passphrase for \"/k/id\" (empty for no passphrase)", []],
    ["Enter same passphrase again: ", "Enter same passphrase again", []],
    ["Line one\nPassword: ", "Line one", ["Password:"]],
    ["", "", []],
  ]) {
    assert.deepEqual(pill("passphrase", prompt), { kind: "unknown", key: "", heading, details, retry: false }, prompt)
  }
})

const HOST_KEY = "The authenticity of host 'h (192.0.2.1)' can't be established.\n" +
  "ED25519 key fingerprint is: SHA256:abc.\n" +
  "Are you sure you want to continue connecting (yes/no/[fingerprint])? "

test("host key questions name the host and its key", () => {
  const r = PromptText.classify("text", HOST_KEY)
  assert.equal(r.kind, "question")
  assert.equal(r.headingKey, "askpass.verifyHostKey")
  assert.deepEqual(r.details, ["The authenticity of host 'h (192.0.2.1)' can't be established.", "ED25519 key fingerprint is: SHA256:abc."])
  assert.equal(r.fingerprint, true)
  assert.equal(r.retry, false)
  assert.equal(PromptText.classify("text", "Warning: x\nAre you sure you want to continue connecting (yes/no)? ").fingerprint, false)
})

test("a question asked again is a retry", () => {
  for (const [prompt, fingerprint] of [["Please type 'yes', 'no' or the fingerprint: ", true], ["Please type 'yes' or 'no': ", false]]) {
    const r = PromptText.classify("text", prompt)
    assert.deepEqual([r.headingKey, r.details, r.retry, r.fingerprint], ["askpass.verifyHostKey", [], true, fingerprint], prompt)
  }
})

test("updated host keys get their own heading", () => {
  const r = PromptText.classify("text", "The server has updated its host keys.\nAccept updated hostkeys? (yes/no): ")
  assert.deepEqual([r.headingKey, r.details], ["askpass.acceptHostKeys", ["The server has updated its host keys."]])
})

test("a server's question keeps its own words", () => {
  const r = pill("text", "(me@host) Trust me\nAre you sure you want to continue connecting (yes/no)? ")
  assert.deepEqual(r, { kind: "question", key: "", heading: "(me@host) Trust me", details: ["Are you sure you want to continue connecting (yes/no)?"], retry: false })
})

test("ssh-add -c confirmations name the key", () => {
  assert.deepEqual(pill("confirm", "Allow use of key /k/id?\nKey fingerprint SHA256:abc."),
    { kind: "confirm", key: "askpass.allowKey", heading: "Allow use of SSH key?", details: ["/k/id", "Key fingerprint SHA256:abc."], retry: false })
  assert.deepEqual(pill("confirm", "Something else?\nmore"),
    { kind: "confirm", key: "", heading: "Something else?", details: ["more"], retry: false })
})

test("user presence is a touch, other notifications aren't", () => {
  assert.deepEqual(pill("notify", "Confirm user presence for key ED25519-SK SHA256:abc"),
    { kind: "touch", key: "askpass.useSecurityKey", heading: "Use security key", details: ["ED25519-SK SHA256:abc"], retry: false })
  assert.equal(PromptText.isTouch("notify", "Confirm user presence for key k"), true)
  assert.equal(PromptText.isTouch("passphrase", "Confirm user presence for key k"), false)
  assert.deepEqual(pill("notify", "Hello\nworld"), { kind: "notify", key: "", heading: "Hello", details: ["world"], retry: false })
})

test("singleLine folds white space", () => {
  assert.equal(PromptText.singleLine("  a\n\tb  c "), "a b c")
  assert.equal(PromptText.singleLine(undefined), "")
})
