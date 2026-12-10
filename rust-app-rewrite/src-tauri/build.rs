//! Builds `resources/kokoctl`, the macOS helper that lets Koko operate other apps (native/macos/kokoctl.swift). Other systems
//! get an empty placeholder so the bundle config stays the same everywhere.
use std::{fs, path::Path, process::Command};

fn main() {
    let out = Path::new("resources/kokoctl");
    let src = Path::new("../../native/macos/kokoctl.swift");
    println!("cargo:rerun-if-changed={}", src.display());
    fs::create_dir_all("resources").expect("create resources");
    if cfg!(target_os = "macos") && src.exists() {
        let ok = Command::new("swiftc").args(["-O", "-swift-version", "5"]).arg(src).arg("-o").arg(out).status().is_ok_and(|s| s.success());
        // with a real signing identity the helper gets a stable signature too, which is what macOS permissions are tied to
        println!("cargo:rerun-if-env-changed=APPLE_SIGNING_IDENTITY");
        if let Ok(id) = std::env::var("APPLE_SIGNING_IDENTITY") {
            if ok && !id.is_empty() && id != "-" {
                let signed = Command::new("codesign").args(["--force", "--sign", &id, "--identifier", "cc.kokodev.koko.kokoctl"]).arg(out).status().is_ok_and(|s| s.success());
                if !signed {
                    println!("cargo:warning=could not sign the app-control helper with the given identity");
                }
            }
        }
        if !ok {
            println!("cargo:warning=swiftc failed: controlling other apps will be unavailable in this build");
            if !out.exists() {
                fs::write(out, "").ok();
            }
        }
    } else if !out.exists() {
        fs::write(out, "").ok();
    }
    tauri_build::build()
}
