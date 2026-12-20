//! Gives `way2go_bridge.dll` a Windows version resource, so the file reports the same product
//! name and version as `way2go.exe`. Code signing checks these fields before it signs the file.

use std::{env, fs};

fn main() {
    println!("cargo:rerun-if-changed=build.rs");
    println!("cargo:rerun-if-changed=../pubspec.yaml");

    let target_os = env::var("CARGO_CFG_TARGET_OS").unwrap_or_default();
    let target_env = env::var("CARGO_CFG_TARGET_ENV").unwrap_or_default();
    if target_os != "windows" || target_env != "msvc" {
        return;
    }

    // The app's version lives in pubspec.yaml, as "major.minor.patch+build".
    let pubspec = fs::read_to_string("../pubspec.yaml").expect("read ../pubspec.yaml");
    let version = pubspec
        .lines()
        .find_map(|line| line.strip_prefix("version:"))
        .map(|v| v.trim().to_owned())
        .expect("pubspec.yaml has a version line");
    let (name, build) = version.split_once('+').unwrap_or((&version, "0"));
    let mut parts = name
        .split('.')
        .chain([build])
        .map(|p| p.parse::<u64>().unwrap_or(0));
    let mut numeric = 0;
    for shift in [48, 32, 16, 0] {
        numeric |= (parts.next().unwrap_or(0) & 0xffff) << shift;
    }

    let mut res = winresource::WindowsResource::new();
    res.set("ProductName", "Way2Go")
        .set("CompanyName", "Way2Go")
        .set("FileDescription", "Way2Go core library")
        .set("InternalName", "way2go_bridge")
        .set("OriginalFilename", "way2go_bridge.dll")
        .set(
            "LegalCopyright",
            "Copyright (C) 2026 The Way2Go contributors. GPL-3.0-or-later.",
        )
        .set("ProductVersion", &version)
        .set("FileVersion", &version)
        .set_version_info(winresource::VersionInfo::PRODUCTVERSION, numeric)
        .set_version_info(winresource::VersionInfo::FILEVERSION, numeric)
        // VFT_DLL
        .set_version_info(winresource::VersionInfo::FILETYPE, 2);
    res.compile().expect("compile the Windows version resource");
}
