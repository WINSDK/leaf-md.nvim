{
  lib,
  rustPlatform,
  pkg-config,
  libghostty-vt,
}:
rustPlatform.buildRustPackage {
  pname = "leaf-md-snap";
  version = "0.1.0";

  src = import ./workspace-src.nix { inherit lib; };
  cargoLock = import ./cargo-lock.nix;
  cargoBuildFlags = [
    "-p"
    "snap"
  ];
  doCheck = false;

  nativeBuildInputs = [ pkg-config ];
  buildInputs = [ libghostty-vt ];

  meta = {
    description = "libghostty-vt PTY snapshot harness for leaf-md.nvim";
    license = lib.licenses.mit;
    platforms = lib.platforms.unix;
    mainProgram = "snap";
  };
}
