{
  lib,
  stdenv,
  vimUtils,
  callPackage,
  leafcore ? callPackage ./nix/leafcore.nix { },
}:
let
  manifest = lib.importTOML ./core/Cargo.toml;
  shlib = "libleafcore${stdenv.hostPlatform.extensions.sharedLibrary}";
in
vimUtils.buildVimPlugin {
  pname = "leaf-md.nvim";
  version = manifest.package.version;

  src = lib.fileset.toSource {
    root = ./.;
    fileset = lib.fileset.unions [
      ./lua
      ./plugin
      ./doc
      ./LICENSE
      ./README.md
    ];
  };

  postInstall = ''
    install -Dm755 "${leafcore}/lib/${shlib}" "$out/lib/${shlib}"
  '';

  nvimRequireCheck = "leaf";

  passthru = {
    inherit leafcore;
  };

  meta = {
    description = "Neovim Markdown reader matching leaf's rendering and Kitty graphics";
    license = lib.licenses.mit;
    platforms = lib.platforms.unix;
  };
}
