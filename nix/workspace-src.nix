{ lib }:
lib.fileset.toSource {
  root = ../.;
  fileset = lib.fileset.unions [
    ../Cargo.toml
    ../Cargo.lock
    ../core/Cargo.toml
    ../core/build.rs
    ../core/src
    ../core/vendor
    ../test/Cargo.toml
    ../test/src
  ];
}
