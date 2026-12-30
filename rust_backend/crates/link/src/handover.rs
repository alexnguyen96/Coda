//! What a person moves to another phone of theirs in one go: the phone that
//! receives shows a public key and a one-time token as a QR code, the phone
//! that sends seals a file for them. Nothing else on the network can read or
//! forge it.
//!
//! X25519 between the receiver's key and one the sender makes for this file,
//! HKDF-SHA256 with the token as salt, then AES-256-GCM with the token as
//! associated data. The file holds the sender's key, the nonce and the box.

use crate::bridge::{BridgeError, BridgeResult, required};
use crate::compare::{decode, encode};
use aes_gcm::aead::{Aead, KeyInit, Payload};
use aes_gcm::{Aes256Gcm, Nonce};
use curve25519_dalek::montgomery::MontgomeryPoint;
use hkdf::Hkdf;
use serde_json::{Value, json};
use sha2::Sha256;
use std::fs;
use std::io::Read;

const INFO: &[u8] = b"coda-handover-v1";
const NONCE_BYTES: usize = 12;
const HEAD_BYTES: usize = 32 + NONCE_BYTES;
/// Both sides hold the whole file.
const MAX_BYTES: u64 = 128 * 1024 * 1024;

/// `linkHandoverKeys`: `{"private", "public"}`, for one handover.
pub(crate) fn keys() -> BridgeResult {
    let private = random::<32>()?;
    Ok(json!({
        "private": encode(&private),
        "public": encode(MontgomeryPoint::mul_base_clamped(private).as_bytes()),
    }))
}

/// `linkHandoverSeal {"public", "token", "input", "output"}`: writes the file
/// `input` sealed to `output`.
pub(crate) fn seal(args: &Value) -> BridgeResult {
    let theirs = value(args, "public")?;
    let token = value(args, "token")?;
    let plain = read(required(args, "input")?)?;
    let mine = random::<32>()?;
    let public = MontgomeryPoint::mul_base_clamped(mine);
    let nonce = random::<NONCE_BYTES>()?;
    let cipher = cipher(mine, theirs, public.to_bytes(), theirs, &token)?;
    let sealed = cipher
        .encrypt(
            &Nonce::from(nonce),
            Payload {
                msg: &plain,
                aad: &token,
            },
        )
        .map_err(|_| BridgeError::Failure("the file could not be sealed".to_owned()))?;
    let mut file = Vec::with_capacity(HEAD_BYTES + sealed.len());
    file.extend_from_slice(public.as_bytes());
    file.extend_from_slice(&nonce);
    file.extend_from_slice(&sealed);
    write(required(args, "output")?, &file)
}

/// `linkHandoverOpen {"private", "token", "input", "output"}`: the reverse.
/// Fails for a file that was not sealed for this key and token.
pub(crate) fn open(args: &Value) -> BridgeResult {
    let mine = value(args, "private")?;
    let token = value(args, "token")?;
    let file = read(required(args, "input")?)?;
    let refused = || BridgeError::Invalid("the file was not sealed for this code".to_owned());
    let (theirs, rest) = file.split_first_chunk::<32>().ok_or_else(refused)?;
    let (nonce, sealed) = rest
        .split_first_chunk::<NONCE_BYTES>()
        .ok_or_else(refused)?;
    let public = MontgomeryPoint::mul_base_clamped(mine);
    let plain = cipher(mine, *theirs, *theirs, public.to_bytes(), &token)?
        .decrypt(
            &Nonce::from(*nonce),
            Payload {
                msg: sealed,
                aad: &token,
            },
        )
        .map_err(|_| refused())?;
    write(required(args, "output")?, &plain)
}

fn cipher(
    mine: [u8; 32],
    theirs: [u8; 32],
    sender: [u8; 32],
    receiver: [u8; 32],
    token: &[u8; 32],
) -> Result<Aes256Gcm, BridgeError> {
    let shared = MontgomeryPoint(theirs).mul_clamped(mine);
    // A key chosen so that everybody knows the result.
    if shared.to_bytes() == [0; 32] {
        return Err(BridgeError::Invalid("not a usable key".to_owned()));
    }
    let mut key = [0; 32];
    Hkdf::<Sha256>::new(Some(token), shared.as_bytes())
        .expand_multi_info(&[INFO, &sender, &receiver], &mut key)
        .expect("32 bytes are a valid length");
    Ok(Aes256Gcm::new(&key.into()))
}

fn random<const N: usize>() -> Result<[u8; N], BridgeError> {
    crate::store::random_bytes::<N>().map_err(BridgeError::Failure)
}

fn value(args: &Value, key: &str) -> Result<[u8; 32], BridgeError> {
    decode(required(args, key)?).ok_or_else(|| BridgeError::Invalid(format!("{key} is no key")))
}

fn read(path: &str) -> Result<Vec<u8>, BridgeError> {
    let failed = |error: std::io::Error| BridgeError::Failure(error.to_string());
    let mut bytes = Vec::new();
    fs::File::open(path)
        .map_err(failed)?
        .take(MAX_BYTES + 1)
        .read_to_end(&mut bytes)
        .map_err(failed)?;
    if bytes.len() as u64 > MAX_BYTES {
        return Err(BridgeError::Invalid("the file is too large".to_owned()));
    }
    Ok(bytes)
}

fn write(path: &str, bytes: &[u8]) -> BridgeResult {
    fs::write(path, bytes).map_err(|error| BridgeError::Failure(error.to_string()))?;
    Ok(Value::Null)
}

#[cfg(test)]
#[path = "handover_tests.rs"]
mod tests;
