//! The sign-in an older speaker on the local network takes: the account's
//! stored credentials, sealed so that only that speaker can open them.
//!
//! The layout is the one librespot (https://github.com/librespot-org/librespot,
//! MIT) opens when it is the speaker.

use aes::cipher::{BlockCipherEncrypt, KeyInit, KeyIvInit, StreamCipher};
use base64::Engine;
use base64::engine::general_purpose::STANDARD;
use num_bigint::BigUint;
use sha1::{Digest, Sha1};

use crate::Failure;
use crate::link::{PRIME, Stored, mac};

/// What a speaker is told to sign in, both parts in Base64.
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct SpeakerSignIn {
    pub blob: String,
    /// The public half of the key it is sealed with.
    pub key: String,
}

const BLOCK: usize = 16;

/// Seals `stored`, the credentials of `user`, for the speaker with the id
/// `speaker` and the public key `speaker_key` in Base64.
pub(crate) fn seal(
    stored: &Stored,
    user: &str,
    speaker: &str,
    speaker_key: &str,
) -> Result<SpeakerSignIn, Failure> {
    let mut random = [0; 95 + BLOCK];
    getrandom::fill(&mut random)
        .map_err(|error| Failure::Unavailable(format!("no random numbers: {error}")))?;
    let (secret, iv) = random.split_at(95);
    seal_with(
        stored,
        user,
        speaker,
        speaker_key,
        secret,
        iv.try_into().expect("16 bytes"),
    )
}

fn seal_with(
    stored: &Stored,
    user: &str,
    speaker: &str,
    speaker_key: &str,
    secret: &[u8],
    iv: [u8; BLOCK],
) -> Result<SpeakerSignIn, Failure> {
    let theirs = STANDARD
        .decode(speaker_key)
        .ok()
        .filter(|key| key.len() > 64)
        .ok_or_else(|| Failure::Unavailable("the speaker is not ready".into()))?;
    let prime = BigUint::from_bytes_be(&PRIME);
    let secret = BigUint::from_bytes_be(secret);
    let public = BigUint::from(2u8).modpow(&secret, &prime).to_bytes_be();
    let shared = BigUint::from_bytes_be(&theirs)
        .modpow(&secret, &prime)
        .to_bytes_be();

    let mut text = STANDARD
        .encode(lock_for(stored, user, speaker))
        .into_bytes();
    let base = Sha1::digest(shared);
    let base = &base[..16];
    let checksum = mac(base, &[b"checksum"]);
    let cipher: [u8; 16] = mac(base, &[b"encryption"])[..16]
        .try_into()
        .expect("16 bytes");
    ctr::Ctr128BE::<aes::Aes128>::new(&cipher.into(), &iv.into()).apply_keystream(&mut text);
    let seal = mac(&checksum, &[&text]);
    Ok(SpeakerSignIn {
        blob: STANDARD.encode([&iv[..], &text, &seal].concat()),
        key: STANDARD.encode(public),
    })
}

/// The credentials as only the device `speaker` reads them.
fn lock_for(stored: &Stored, user: &str, speaker: &str) -> Vec<u8> {
    let mut data = vec![b'I'];
    length(&mut data, user.len());
    data.extend_from_slice(user.as_bytes());
    data.push(b'P');
    length(&mut data, stored.kind as usize);
    data.push(b'Q');
    length(&mut data, stored.data.len());
    data.extend_from_slice(&stored.data);
    let padding = BLOCK - data.len() % BLOCK;
    data.resize(data.len() + padding - 1, 0);
    data.push(padding as u8);
    for at in BLOCK..data.len() {
        data[at] ^= data[at - BLOCK];
    }

    let cipher = aes::Aes192::new(&key_for(user, speaker).into());
    for block in data.as_chunks_mut::<BLOCK>().0 {
        let mut whole = (*block).into();
        cipher.encrypt_block(&mut whole);
        *block = whole.into();
    }
    data
}

/// The key made of the names of both: PBKDF2 with 256 rounds, hashed again.
fn key_for(user: &str, speaker: &str) -> [u8; 24] {
    let secret = Sha1::digest(speaker);
    let mut round = mac(&secret, &[user.as_bytes(), &1u32.to_be_bytes()]);
    let mut sum = round;
    for _ in 1..0x100 {
        round = mac(&secret, &[&round]);
        for (byte, next) in sum.iter_mut().zip(round) {
            *byte ^= next;
        }
    }
    let mut key = [0; 24];
    key[..20].copy_from_slice(&Sha1::digest(sum));
    key[20..].copy_from_slice(&20u32.to_be_bytes());
    key
}

/// A length in one byte, or in two from 128 on.
fn length(data: &mut Vec<u8>, length: usize) {
    if length < 0x80 {
        data.push(length as u8);
    } else {
        data.push(length as u8 | 0x80);
        data.push((length >> 7) as u8);
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use aes::cipher::BlockCipherDecrypt;

    /// Opens a sign-in as the speaker with the private key `secret` does.
    fn open(sent: &SpeakerSignIn, secret: &BigUint, user: &str, speaker: &str) -> Vec<u8> {
        let prime = BigUint::from_bytes_be(&PRIME);
        let theirs = BigUint::from_bytes_be(&STANDARD.decode(&sent.key).unwrap());
        let base = Sha1::digest(theirs.modpow(secret, &prime).to_bytes_be());
        let blob = STANDARD.decode(&sent.blob).unwrap();
        let (iv, rest) = blob.split_at(16);
        let (text, seal) = rest.split_at(rest.len() - 20);
        assert_eq!(seal, mac(&mac(&base[..16], &[b"checksum"]), &[text]));
        let key: [u8; 16] = mac(&base[..16], &[b"encryption"])[..16].try_into().unwrap();
        let iv: [u8; 16] = iv.try_into().unwrap();
        let mut text = text.to_vec();
        ctr::Ctr128BE::<aes::Aes128>::new(&key.into(), &iv.into()).apply_keystream(&mut text);

        let mut data = STANDARD.decode(text).unwrap();
        let cipher = aes::Aes192::new(&key_for(user, speaker).into());
        for block in data.as_chunks_mut::<BLOCK>().0 {
            let mut whole = (*block).into();
            cipher.decrypt_block(&mut whole);
            *block = whole.into();
        }
        for at in (BLOCK..data.len()).rev() {
            data[at] ^= data[at - BLOCK];
        }
        data
    }

    #[test]
    fn a_speaker_opens_what_was_sealed_for_it() {
        let prime = BigUint::from_bytes_be(&PRIME);
        let secret = BigUint::from_bytes_be(&[7; 95]);
        let public = STANDARD.encode(BigUint::from(2u8).modpow(&secret, &prime).to_bytes_be());
        let stored = Stored {
            kind: 1,
            data: vec![0x5a; 200],
        };
        let sent = seal(&stored, "someone", "speaker-1", &public).unwrap();
        let data = open(&sent, &secret, "someone", "speaker-1");
        assert_eq!(data[0], b'I');
        assert_eq!(data[1], 7);
        assert_eq!(&data[2..9], b"someone");
        assert_eq!(&data[9..12], &[b'P', 1, b'Q']);
        // 200 takes two bytes: the lower seven bits first.
        assert_eq!(&data[12..14], &[0xc8, 1]);
        assert_eq!(&data[14..214], &[0x5a; 200]);
        assert_eq!(data.len() % 16, 0);
        assert_eq!(usize::from(*data.last().unwrap()), data.len() - 214);

        // Another speaker reads nothing in it.
        let other = open(&sent, &secret, "someone", "speaker-2");
        assert_ne!(&other[..9], &data[..9]);
        // No two are alike.
        let again = seal(&stored, "someone", "speaker-1", &public).unwrap();
        assert_ne!(again, sent);
    }

    #[test]
    fn a_speaker_without_a_key_is_not_ready() {
        let stored = Stored {
            kind: 1,
            data: vec![1],
        };
        for key in ["", "SU5WQUxJRA==", "no key"] {
            assert!(matches!(
                seal(&stored, "someone", "speaker-1", key),
                Err(Failure::Unavailable(_))
            ));
        }
    }

    #[test]
    fn the_key_of_a_speaker_is_the_known_one() {
        let key = key_for("someone", "speaker-1");
        assert_eq!(key[20..], [0, 0, 0, 20]);
        assert_eq!(
            key[..20]
                .iter()
                .map(|byte| format!("{byte:02x}"))
                .collect::<String>(),
            // As Python's hashlib has it.
            EXPECTED
        );
    }
    const EXPECTED: &str = "f82c4352cce91c4e26f310f5a3a2d821d635caa9";
}
