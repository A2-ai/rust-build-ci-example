//! The shared library of both binaries.
//!
//! `self_test` runs every native dependency with known answers. Release builds run it on the machine they target, so a
//! binary that links but computes wrongly (a bad assembly path, a missing CPU feature) fails before it is published.

use std::io::{Cursor, Read, Write};
use std::sync::Arc;

/// One check's outcome: its name, and an error if it failed.
pub struct Check {
    pub name: &'static str,
    pub result: Result<(), String>,
}

type CheckFn = fn() -> Result<(), String>;

/// Runs every check, in order, each on its own thread.
pub fn self_test() -> Vec<Check> {
    let checks: [(&'static str, CheckFn); 6] = [
        ("ring sha256", ring_sha256),
        ("ring aes-256-gcm", ring_aes_gcm),
        ("blake3", blake3_known_answer),
        ("rustls client config", rustls_config),
        ("deflate round trip", deflate_round_trip),
        ("zip round trip", zip_round_trip),
    ];
    checks
        .into_iter()
        .map(|(name, check)| Check {
            name,
            result: std::thread::spawn(check)
                .join()
                .unwrap_or_else(|_| Err("panicked".to_string())),
        })
        .collect()
}

fn hex(bytes: &[u8]) -> String {
    bytes.iter().map(|b| format!("{b:02x}")).collect()
}

fn expect(what: &str, got: String, want: &str) -> Result<(), String> {
    if got == want {
        Ok(())
    } else {
        Err(format!("{what}: got {got}, want {want}"))
    }
}

/// SHA-256 of "abc" (FIPS 180-2, appendix B.1).
fn ring_sha256() -> Result<(), String> {
    let digest = ring::digest::digest(&ring::digest::SHA256, b"abc");
    expect(
        "sha256(abc)",
        hex(digest.as_ref()),
        "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
    )
}

/// AES-256-GCM seal then open: this goes through ring's assembly on x86_64 and aarch64.
fn ring_aes_gcm() -> Result<(), String> {
    use ring::aead::{AES_256_GCM, Aad, LessSafeKey, Nonce, UnboundKey};
    let key = LessSafeKey::new(UnboundKey::new(&AES_256_GCM, &[7; 32]).map_err(|e| e.to_string())?);
    let message = b"the quick brown fox".to_vec();
    let mut sealed = message.clone();
    key.seal_in_place_append_tag(
        Nonce::assume_unique_for_key([1; 12]),
        Aad::empty(),
        &mut sealed,
    )
    .map_err(|e| e.to_string())?;
    if sealed[..message.len()] == message[..] {
        return Err("sealing left the text unchanged".to_string());
    }
    let opened = key
        .open_in_place(
            Nonce::assume_unique_for_key([1; 12]),
            Aad::empty(),
            &mut sealed,
        )
        .map_err(|e| e.to_string())?;
    if opened == &message[..] {
        Ok(())
    } else {
        Err("opening did not give the text back".to_string())
    }
}

/// BLAKE3 of "abc", from the reference implementation. The input is long enough to reach the SIMD paths too.
fn blake3_known_answer() -> Result<(), String> {
    expect(
        "blake3(abc)",
        blake3::hash(b"abc").to_hex().to_string(),
        "6437b3ac38465133ffb63b75273a8db548c558465d79db03fd359c6cd5bd9d85",
    )?;
    let long = vec![0xa5u8; 1 << 20];
    let mut hasher = blake3::Hasher::new();
    for chunk in long.chunks(4096) {
        hasher.update(chunk);
    }
    expect(
        "blake3 of 1 MiB, whole and in chunks",
        hasher.finalize().to_hex().to_string(),
        blake3::hash(&long).to_hex().as_str(),
    )
}

/// A TLS client configuration with the ring provider and the bundled roots. No network.
fn rustls_config() -> Result<(), String> {
    let mut roots = rustls::RootCertStore::empty();
    roots.extend(webpki_roots::TLS_SERVER_ROOTS.iter().cloned());
    if roots.is_empty() {
        return Err("no root certificates".to_string());
    }
    // rustls 0.23.48 deprecates the ring provider in favour of aws-lc-rs, for post-quantum key exchange. ring is kept
    // here because the tools this example stands in for use it; aws-lc-rs needs cmake to build, which is a separate test.
    #[allow(deprecated)]
    let provider = Arc::new(rustls::crypto::ring::default_provider());
    rustls::ClientConfig::builder_with_provider(provider)
        .with_safe_default_protocol_versions()
        .map_err(|e| e.to_string())?
        .with_root_certificates(roots)
        .with_no_client_auth();
    Ok(())
}

fn deflate_round_trip() -> Result<(), String> {
    let text = "a line that repeats\n".repeat(1000);
    let mut encoder = flate2::write::GzEncoder::new(Vec::new(), flate2::Compression::default());
    encoder
        .write_all(text.as_bytes())
        .map_err(|e| e.to_string())?;
    let packed = encoder.finish().map_err(|e| e.to_string())?;
    if packed.len() >= text.len() / 10 {
        return Err(format!("{} bytes packed to {}", text.len(), packed.len()));
    }
    let mut unpacked = String::new();
    flate2::read::GzDecoder::new(&packed[..])
        .read_to_string(&mut unpacked)
        .map_err(|e| e.to_string())?;
    if unpacked == text {
        Ok(())
    } else {
        Err("gzip round trip changed the text".to_string())
    }
}

fn zip_round_trip() -> Result<(), String> {
    let mut writer = zip::ZipWriter::new(Cursor::new(Vec::new()));
    let options = zip::write::SimpleFileOptions::default()
        .compression_method(zip::CompressionMethod::Deflated);
    writer
        .start_file("hello.txt", options)
        .map_err(|e| e.to_string())?;
    writer
        .write_all(b"hello from a zip")
        .map_err(|e| e.to_string())?;
    let bytes = writer.finish().map_err(|e| e.to_string())?.into_inner();
    let mut archive = zip::ZipArchive::new(Cursor::new(bytes)).map_err(|e| e.to_string())?;
    let mut text = String::new();
    archive
        .by_name("hello.txt")
        .map_err(|e| e.to_string())?
        .read_to_string(&mut text)
        .map_err(|e| e.to_string())?;
    expect("zip entry", text, "hello from a zip")
}

/// The shared command line of both binaries: `--version`, `self-test`, and nothing else.
/// Returns the process exit code.
pub fn main(name: &str, version: &str, commit: &str, args: &[String]) -> i32 {
    match args.first().map(String::as_str) {
        Some("--version" | "-V") => {
            println!("{name} {version} ({commit})");
            0
        }
        Some("self-test") => {
            let mut failed = 0;
            for check in self_test() {
                match check.result {
                    Ok(()) => println!("ok    {}", check.name),
                    Err(e) => {
                        failed += 1;
                        println!("FAIL  {}: {e}", check.name);
                    }
                }
            }
            println!(
                "{} on {}-{}",
                name,
                std::env::consts::ARCH,
                std::env::consts::OS
            );
            i32::from(failed > 0)
        }
        _ => {
            eprintln!("usage: {name} --version | self-test");
            2
        }
    }
}

#[cfg(test)]
mod tests {
    #[test]
    fn every_check_passes() {
        for check in super::self_test() {
            assert!(check.result.is_ok(), "{}: {:?}", check.name, check.result);
        }
    }
}
