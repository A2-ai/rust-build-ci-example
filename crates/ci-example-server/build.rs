//! Puts the commit into `--version`. Reads it from git, and falls back to `CI_EXAMPLE_COMMIT`, for builds where git
//! cannot run or the checkout has no `.git`.
use std::process::Command;

fn main() {
    let from_git = Command::new("git")
        .args(["rev-parse", "--short=7", "HEAD"])
        .output()
        .ok()
        .filter(|out| out.status.success())
        .and_then(|out| String::from_utf8(out.stdout).ok())
        .map(|s| s.trim().to_string())
        .filter(|s| !s.is_empty());
    let commit = from_git
        .or_else(|| {
            std::env::var("CI_EXAMPLE_COMMIT")
                .ok()
                .filter(|s| !s.is_empty())
        })
        .unwrap_or_else(|| "unknown".to_string());
    println!("cargo:rustc-env=CI_EXAMPLE_COMMIT={commit}");
    println!("cargo:rerun-if-env-changed=CI_EXAMPLE_COMMIT");
    println!("cargo:rerun-if-changed=../../.git/HEAD");
}
