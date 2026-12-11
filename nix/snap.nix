{
  lib,
  stdenv,
  pkg-config,
  libghostty-vt,
  zlib,
}:
stdenv.mkDerivation {
  pname = "leaf-md-snap";
  version = "0.1.0";

  src = lib.fileset.toSource {
    root = ../test;
    fileset = ../test/snap.c;
  };

  nativeBuildInputs = [ pkg-config ];
  buildInputs = [
    libghostty-vt
    zlib
  ];

  buildPhase = ''
    runHook preBuild
    $CC -O2 -Wall -o snap snap.c $(pkg-config --cflags --libs libghostty-vt zlib) ${lib.optionalString stdenv.hostPlatform.isLinux "-lutil"}
    runHook postBuild
  '';

  installPhase = ''
    runHook preInstall
    install -Dm755 snap "$out/bin/snap"
    runHook postInstall
  '';

  meta = {
    description = "libghostty-vt PTY snapshot harness for leaf-md.nvim";
    license = lib.licenses.mit;
    platforms = lib.platforms.unix;
    mainProgram = "snap";
  };
}
