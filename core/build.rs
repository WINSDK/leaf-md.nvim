//! Compiles the Highlights lexers to Rust, as leaf's build.rs does.

fn main() {
    println!("cargo:rerun-if-changed=vendor/highlights.wasm");
    let options = wasm2rs::TranspileOptions::default()
        .with_entry_exports(Some(vec!["highlight".into()]))
        .with_named_exports(true)
        .with_named_imports(true)
        .with_reentrant_imports(true)
        .with_call_depth_limit(Some(128));
    wasm2rs::build::transpile_to_out_dir_with_options("vendor/highlights.wasm", "highlights.rs", &options)
        .expect("compile the bundled Highlights lexers");
}
