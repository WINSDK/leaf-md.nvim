{
  lib,
  stdenv,
  rustPlatform,
}:
let
  manifest = lib.importTOML ../core/Cargo.toml;
  shlib = "libleafcore${stdenv.hostPlatform.extensions.sharedLibrary}";
in
rustPlatform.buildRustPackage {
  pname = manifest.package.name;
  version = manifest.package.version;

  src = lib.fileset.toSource {
    root = ../core;
    fileset = lib.fileset.unions [
      ../core/Cargo.toml
      ../core/Cargo.lock
      ../core/build.rs
      ../core/src
      ../core/vendor
    ];
  };

  cargoLock.lockFile = ../core/Cargo.lock;

  # `cargo install` skips cdylib-only crates; install the shared library directly.
  installPhase = ''
    runHook preInstall
    lib_path=$(find target -maxdepth 3 -type f -name '${shlib}' -path '*/release/*' | head -n1)
    if [ -z "$lib_path" ]; then
      echo "Expected ${shlib} under target/*/release/" >&2
      exit 1
    fi
    install -Dm755 "$lib_path" "$out/lib/${shlib}"
    runHook postInstall
  '';

  meta = {
    description = "Native parser, syntax highlighter, and figure renderer for leaf-md.nvim";
    license = lib.licenses.mit;
    platforms = lib.platforms.unix;
  };
}
