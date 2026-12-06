//! The shared library of both binaries.
//!
//! `self_test` exercises each native dependency. Most checks compare against answers from outside the library:
//! published test vectors (SHA-256, AES-256-GCM, short-input BLAKE3), a tampered message that must be refused, and
//! gzip and zip files packed by other tools. Some do not: the 1 MiB BLAKE3 check compares the library with itself
//! (whole against chunked), the TLS check only builds a client configuration (no handshake, no certificate check), and
//! the gzip and zip round trips decode what the same library encoded. The checks run one at a time, each on its own
//! thread, so nothing runs concurrently. Release builds run it on the machine they target, so a binary that links but
//! computes wrongly fails before it is published. It is a smoke test of the build, not a test of the libraries: it
//! runs on one CPU, so it reaches only the assembly paths that CPU selects, and it uses no network.

use std::io::{Cursor, Read, Write};
use std::sync::Arc;

/// One check's outcome: its name, and an error if it failed.
pub struct Check {
    pub name: &'static str,
    pub result: Result<(), String>,
}

type CheckFn = fn() -> Result<(), String>;

/// Runs every check, in order.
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
        // Each check runs on a thread of its own so that a panic is reported as that check failing.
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

/// AES-256-GCM against a published answer, then a seal and open, then a tampered message that must be refused. This
/// goes through ring's assembly on x86_64 and aarch64.
fn ring_aes_gcm() -> Result<(), String> {
    use ring::aead::{AES_256_GCM, Aad, LessSafeKey, Nonce, UnboundKey};
    let err = |e: ring::error::Unspecified| e.to_string();

    // Test case 14 of the GCM specification (McGrew and Viega): a zero key, a zero nonce, 16 zero bytes.
    let zero_key = LessSafeKey::new(UnboundKey::new(&AES_256_GCM, &[0; 32]).map_err(err)?);
    let mut block = vec![0u8; 16];
    zero_key
        .seal_in_place_append_tag(
            Nonce::assume_unique_for_key([0; 12]),
            Aad::empty(),
            &mut block,
        )
        .map_err(err)?;
    expect(
        "AES-256-GCM test case 14, ciphertext then tag",
        hex(&block),
        "cea7403d4d606b6e074ec5d3baf39d18d0d1c8a799996bf0265b98b5d48ab919",
    )?;

    let key = LessSafeKey::new(UnboundKey::new(&AES_256_GCM, &[7; 32]).map_err(err)?);
    let message = b"the quick brown fox".to_vec();
    let mut sealed = message.clone();
    key.seal_in_place_append_tag(
        Nonce::assume_unique_for_key([1; 12]),
        Aad::empty(),
        &mut sealed,
    )
    .map_err(err)?;
    let mut tampered = sealed.clone();
    tampered[0] ^= 1;
    let opened = key
        .open_in_place(
            Nonce::assume_unique_for_key([1; 12]),
            Aad::empty(),
            &mut sealed,
        )
        .map_err(err)?;
    if opened != &message[..] {
        return Err("opening did not give the text back".to_string());
    }
    if key
        .open_in_place(
            Nonce::assume_unique_for_key([1; 12]),
            Aad::empty(),
            &mut tampered,
        )
        .is_ok()
    {
        return Err("a tampered message was accepted".to_string());
    }
    Ok(())
}

/// BLAKE3 of "abc", from the reference implementation. The 1 MiB input reaches the SIMD paths, but is only checked
/// against the same library hashing it in chunks.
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

/// A TLS client configuration with the ring provider and the bundled roots. This builds the configuration only: no
/// handshake and no certificate check, since the release checks run without network.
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

/// The text in `fixtures/`, packed there by the system `gzip` and Info-ZIP `zip`: encoders other than the ones under
/// test, so a decoder fault cannot hide behind a matching encoder fault.
fn fixture_text() -> String {
    (0..300)
        .map(|i| format!("line {i}, written by an encoder other than the one under test\n"))
        .collect()
}
const FIXTURE_SHA256: &str = "744749d2287fb9571a33efa12867d49fd401bfe71c9fe1f4aeb9281776f05a56";

fn check_fixture(what: &str, text: &str) -> Result<(), String> {
    let digest = ring::digest::digest(&ring::digest::SHA256, text.as_bytes());
    expect(what, hex(digest.as_ref()), FIXTURE_SHA256)
}

fn deflate_round_trip() -> Result<(), String> {
    let mut unpacked = String::new();
    flate2::read::GzDecoder::new(&include_bytes!("../fixtures/fixture.txt.gz")[..])
        .read_to_string(&mut unpacked)
        .map_err(|e| e.to_string())?;
    check_fixture("gzip fixture, unpacked", &unpacked)?;

    let text = fixture_text();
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
    check_fixture("gzip round trip", &unpacked)
}

fn zip_round_trip() -> Result<(), String> {
    let mut archive =
        zip::ZipArchive::new(Cursor::new(&include_bytes!("../fixtures/fixture.zip")[..]))
            .map_err(|e| e.to_string())?;
    let mut text = String::new();
    archive
        .by_name("fixture.txt")
        .map_err(|e| e.to_string())?
        .read_to_string(&mut text)
        .map_err(|e| e.to_string())?;
    check_fixture("zip fixture, unpacked", &text)?;

    let mut writer = zip::ZipWriter::new(Cursor::new(Vec::new()));
    let options = zip::write::SimpleFileOptions::default()
        .compression_method(zip::CompressionMethod::Deflated);
    writer
        .start_file("fixture.txt", options)
        .map_err(|e| e.to_string())?;
    writer
        .write_all(fixture_text().as_bytes())
        .map_err(|e| e.to_string())?;
    let bytes = writer.finish().map_err(|e| e.to_string())?.into_inner();
    let mut archive = zip::ZipArchive::new(Cursor::new(bytes)).map_err(|e| e.to_string())?;
    let mut text = String::new();
    archive
        .by_name("fixture.txt")
        .map_err(|e| e.to_string())?
        .read_to_string(&mut text)
        .map_err(|e| e.to_string())?;
    check_fixture("zip round trip", &text)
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
