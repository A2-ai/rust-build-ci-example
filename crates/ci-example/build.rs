//! Puts the commit into `--version`, as exactly seven hex digits. Reads the full hash from git and falls back to
//! `CI_EXAMPLE_COMMIT` (a full hash, such as `$GITHUB_SHA`) for builds where git cannot run or the checkout has no
//! `.git`. It cuts the hash itself rather than asking git for a short one, which git lengthens when seven digits are
//! ambiguous.
use std::process::Command;

fn main() {
    let from_git = Command::new("git")
        .args(["rev-parse", "HEAD"])
        .output()
        .ok()
        .filter(|out| out.status.success())
        .and_then(|out| String::from_utf8(out.stdout).ok());
    let commit = from_git
        .or_else(|| std::env::var("CI_EXAMPLE_COMMIT").ok())
        .map(|s| s.trim().to_ascii_lowercase())
        .filter(|s| s.len() >= 7 && s.bytes().all(|b| b.is_ascii_hexdigit()))
        .map(|s| s[..7].to_string())
        .unwrap_or_else(|| "unknown".to_string());
    println!("cargo:rustc-env=CI_EXAMPLE_COMMIT={commit}");
    println!("cargo:rerun-if-env-changed=CI_EXAMPLE_COMMIT");
    // HEAD names a branch; the branch moves in refs/heads, or in packed-refs after a gc.
    for path in ["HEAD", "refs/heads", "packed-refs"] {
        println!("cargo:rerun-if-changed=../../.git/{path}");
    }
}
