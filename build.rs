use std::{env, path::PathBuf, process::Command};

fn main() {
    println!("cargo:rerun-if-changed=native/MinuteBar.m");
    println!("cargo:rerun-if-changed=native/engine.h");
    let arch = match env::var("TARGET").unwrap().as_str() {
        "aarch64-apple-darwin" => "arm64",
        "x86_64-apple-darwin" => "x86_64",
        target => panic!("MinuteBar requires macOS, got {target}"),
    };
    let out = PathBuf::from(env::var_os("OUT_DIR").unwrap()).join("MinuteBar.o");
    let status = Command::new("xcrun")
        .args([
            "clang",
            "-arch",
            arch,
            "-fobjc-arc",
            "-mmacosx-version-min=13.0",
            "-O2",
            "-Wall",
            "-Wextra",
            "-Werror",
            "-c",
            "native/MinuteBar.m",
            "-o",
        ])
        .arg(&out)
        .status()
        .expect("run xcrun clang");
    assert!(status.success(), "compile AppKit interface");
    println!("cargo:rustc-link-arg={}", out.display());
    for framework in ["AppKit", "Carbon", "UserNotifications"] {
        println!("cargo:rustc-link-lib=framework={framework}");
    }
}
