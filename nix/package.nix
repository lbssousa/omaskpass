# Builds the same files as packaging/PKGBUILD: the binary in bin/ and the
# shell plugin in share/omaskpass/plugin. The version comes from Cargo.toml.
{
  lib,
  rustPlatform,
  util-linux,
  openssh,
  libsecret,
}:
let
  cargoToml = (lib.importTOML ../Cargo.toml).package;
in
rustPlatform.buildRustPackage {
  pname = cargoToml.name;
  inherit (cargoToml) version;

  src = lib.fileset.toSource {
    root = ../.;
    fileset = lib.fileset.unions [
      ../Cargo.toml
      ../Cargo.lock
      ../src
      ../tests
      ../manifest.json
      ../SshAskpassDialog.qml
      ../SshAskpassService.qml
      ../FieldEditor.js
      ../PromptText.js
      ../i18n
    ];
  };

  cargoLock.lockFile = ../Cargo.lock;

  # secret-tool and ssh-keygen are looked up at /usr/bin, which Nix doesn't have.
  postPatch = ''
    substituteInPlace src/keyring.rs \
      --replace-fail /usr/bin/secret-tool ${lib.getExe' libsecret "secret-tool"} \
      --replace-fail /usr/bin/ssh-keygen ${lib.getExe' openssh "ssh-keygen"}
  '';

  # tests/askpass.rs signals the binary with kill(1) and uses real keys.
  nativeCheckInputs = [
    util-linux
    openssh
  ];

  postInstall = ''
    install -Dm644 -t $out/share/omaskpass/plugin manifest.json SshAskpassDialog.qml SshAskpassService.qml FieldEditor.js PromptText.js
    cp -r i18n $out/share/omaskpass/plugin/
  '';

  meta = {
    description = cargoToml.description;
    homepage = "https://github.com/lbssousa/omaskpass";
    license = lib.licenses.mit;
    mainProgram = "omaskpass";
    platforms = lib.platforms.linux;
  };
}
