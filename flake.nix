{
  description = "Neovim Markdown reader matching leaf's rendering and Kitty graphics";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-unstable";
    leaf = {
      url = "github:DeepanshuMishraa/leaf/6efc88b64f3f11b8b2dcd779762b2c713cd3f02b";
    };
  };

  outputs =
    {
      self,
      nixpkgs,
      leaf,
    }:
    let
      systems = [
        "x86_64-linux"
        "aarch64-linux"
        "x86_64-darwin"
        "aarch64-darwin"
      ];
      forAllSystems = f: nixpkgs.lib.genAttrs systems (system: f nixpkgs.legacyPackages.${system});
    in
    {
      packages = forAllSystems (
        pkgs:
        let
          leafcore = pkgs.callPackage ./nix/leafcore.nix { };
          leaf-md-nvim = pkgs.callPackage ./package.nix { inherit leafcore; };
          snap = pkgs.callPackage ./nix/snap.nix { };
        in
        {
          inherit leafcore leaf-md-nvim snap;
          default = leaf-md-nvim;
        }
      );

      apps = forAllSystems (
        pkgs:
        let
          system = pkgs.stdenv.hostPlatform.system;
          plugin = self.packages.${system}.leaf-md-nvim;
          leafcore = self.packages.${system}.leafcore;
          snap = self.packages.${system}.snap;
          leafBin = "${leaf.packages.${system}.default}/bin/leaf";
          shlib = "libleafcore${pkgs.stdenv.hostPlatform.extensions.sharedLibrary}";
          testSuite = pkgs.lib.fileset.toSource {
            root = ./test;
            fileset = pkgs.lib.fileset.unions [
              ./test/run.sh
              ./test/compare.sh
              ./test/nvim.sh
              ./test/cases
            ];
          };
          nvim = pkgs.wrapNeovim pkgs.neovim-unwrapped {
            withPython3 = false;
            withRuby = false;
            withNodeJs = false;
            configure.packages.leaf.start = [ plugin ];
          };
          launcher = pkgs.writeShellApplication {
            name = "leaf-nvim";
            runtimeInputs = [
              pkgs.nodejs
              pkgs.curl
            ];
            text = ''
              exec "${nvim}/bin/nvim" "$@"
            '';
          };
          mkTestApp =
            name: script:
            pkgs.writeShellApplication {
              inherit name;
              runtimeInputs = [
                pkgs.neovim
                pkgs.nodejs
                pkgs.python3
                pkgs.curl
                pkgs.coreutils
                pkgs.diffutils
                pkgs.gitMinimal
              ];
              text = ''
                export SNAP_BIN="${snap}/bin/snap"
                export LEAF="''${LEAF:-${leafBin}}"
                export LEAF_CORE_LIB="''${LEAF_CORE_LIB:-${leafcore}/lib/${shlib}}"
                root=$(git rev-parse --show-toplevel 2>/dev/null || pwd)
                if [ -x "$root/test/${script}" ]; then
                  export LEAF_PLUGIN_DIR="''${LEAF_PLUGIN_DIR:-$root}"
                  exec "$root/test/${script}" "$@"
                fi
                export LEAF_PLUGIN_DIR="''${LEAF_PLUGIN_DIR:-${plugin}}"
                export OUT="''${OUT:-$PWD/leaf-test-out}"
                exec "${testSuite}/${script}" "$@"
              '';
            };
          testRunner = mkTestApp "leaf-md-test" "run.sh";
          compareRunner = mkTestApp "leaf-md-compare" "compare.sh";
        in
        {
          default = {
            type = "app";
            program = "${launcher}/bin/leaf-nvim";
            meta = {
              description = "Neovim preconfigured with leaf-md.nvim, node, and curl";
            };
          };
          test = {
            type = "app";
            program = "${testRunner}/bin/leaf-md-test";
            meta = {
              description = "Run the full libghostty-vt comparison suite against upstream leaf";
            };
          };
          compare = {
            type = "app";
            program = "${compareRunner}/bin/leaf-md-compare";
            meta = {
              description = "Compare :Leaf against upstream leaf on a single Markdown file";
            };
          };
        }
      );

      overlays.default = final: prev: {
        leafcore = final.callPackage ./nix/leafcore.nix { };
        leaf-md-nvim = final.callPackage ./package.nix {
          inherit (final) leafcore;
        };
        vimPlugins = prev.vimPlugins // {
          leaf-md-nvim = final.leaf-md-nvim;
        };
      };

      devShells = forAllSystems (pkgs: {
        default = pkgs.mkShell {
          buildInputs = [
            pkgs.libghostty-vt
            pkgs.zlib
          ];
          packages = with pkgs; [
            rustc
            cargo
            rust-analyzer
            clippy
            rustfmt
            neovim
            pkg-config
            nodejs
            python3
            curl
            stylua
            nixfmt
          ];
        };
      });

      checks = forAllSystems (
        pkgs:
        let
          system = pkgs.stdenv.hostPlatform.system;
          leafcore = self.packages.${system}.leafcore;
          leaf-md-nvim = self.packages.${system}.leaf-md-nvim;
          snap = self.packages.${system}.snap;
        in
        {
          inherit leafcore leaf-md-nvim snap;

          nvim-smoke =
            pkgs.runCommand "leaf-md-nvim-smoke"
              {
                nativeBuildInputs = [ pkgs.neovim ];
              }
              ''
                export HOME=$(mktemp -d)
                nvim --headless --clean \
                  --cmd "set rtp^=${leaf-md-nvim}" \
                  -c 'lua
                    local core = require("leaf.core")
                    local doc = require("leaf.document")
                    local render = require("leaf.render")
                    assert(core.lossy("hello") == "hello")
                    local events = core.events("# Title\n\nHello **world**\n", false)
                    assert(#events > 0)
                    assert(core.syntax("fn main() {}", "rust") ~= "")
                    local md = doc.from_bytes("---\ntitle: test\n---\n# Hi\n")
                    assert(md == "# Hi\n")
                    local layout = render.layout(md, 76)
                    assert(#layout.rows > 0)
                    local id, localized = core.doc_open("# Hi\n\n$x^2$\n", ".", false)
                    assert(type(id) == "number" and #localized > 0)
                    core.doc_close(id)
                  ' \
                  -c 'qa!'
                touch "$out"
              '';
        }
      );

      formatter = forAllSystems (pkgs: pkgs.nixfmt);
    };
}
