//! How a receiver of AirPlay 2 gets to know this app, which is HomeKit's
//! way. Speakers take a fixed code or their password and forget it with the
//! connection. An Apple TV or a TV shows a code once, and from then on both
//! sides know each other by their keys.
//!
//! The order of the messages was learned from pyatv (MIT License, copyright
//! Pierre Ståhl), <https://github.com/postlund/pyatv>.

use super::rtsp::{Failure, Rtsp};
use super::sealed::Lock;
use num_bigint::BigUint;
use ring::agreement::{self, EphemeralPrivateKey, X25519};
use ring::digest::{Context, SHA512};
use ring::hkdf::{HKDF_SHA256, HKDF_SHA512, Salt};
use ring::rand::SystemRandom;
use ring::signature::{ED25519, Ed25519KeyPair, KeyPair, UnparsedPublicKey};

/// What takes the place of the code where nobody is asked for one.
pub(crate) const OPEN: &str = "3939";
const NAME: &[u8] = b"Pair-Setup";
/// The 3072-bit group of RFC 3526, whose generator is 5 here.
pub(super) const PRIME: &str = "\
    FFFFFFFFFFFFFFFFC90FDAA22168C234C4C6628B80DC1CD129024E088A67CC74\
    020BBEA63B139B22514A08798E3404DDEF9519B3CD3A431B302B0A6DF25F1437\
    4FE1356D6D51C245E485B576625E7EC6F44C42E9A637ED6B0BFF5CB6F406B7ED\
    EE386BFB5A899FA5AE9F24117C4B1FE649286651ECE45B3DC2007CB8A163BF05\
    98DA48361C55D39A69163FA8FD24CF5F83655D23DCA3AD961C62F356208552BB\
    9ED529077096966D670C354E4ABC9804F1746C08CA18217C32905E462E36CE3B\
    E39E772C180E86039B2783A2EC07A28FB5C55DF06F4C52C9DE2BCBF695581718\
    3995497CEA956AE515D2261898FA051015728E5A8AAAC42DAD33170D04507A33\
    A85521ABDF1CBA64ECFB850458DBEF0A8AEA71575D060C7DB3970F85A6E1E4C7\
    ABF5AE8CDB0933D71E8C94E04A25619DCEE3D2261AD2EE6BF12FFA06D98A0864\
    D87602733EC86A64521F2B18177B200CBBE117577A615D6C770988C0BAD946E2\
    08E24FA074E5AB3143DB5BFCE0FD108E4B82D120A93AD2CAFFFFFFFFFFFFFFFF";
const WIDTH: usize = 384;
const TIRED: &str = "The AirPlay device takes no more tries for now";

pub(super) mod tag {
    pub(in crate::airplay) const METHOD: u8 = 0;
    pub(in crate::airplay) const IDENTIFIER: u8 = 1;
    pub(in crate::airplay) const SALT: u8 = 2;
    pub(in crate::airplay) const PUBLIC_KEY: u8 = 3;
    pub(in crate::airplay) const PROOF: u8 = 4;
    pub(in crate::airplay) const SEALED: u8 = 5;
    pub(in crate::airplay) const STATE: u8 = 6;
    pub(in crate::airplay) const ERROR: u8 = 7;
    pub(in crate::airplay) const SIGNATURE: u8 = 10;
    pub(in crate::airplay) const FLAGS: u8 = 19;
}

/// Tag and value, where a long value goes in parts of 255 bytes.
pub(super) fn write(fields: &[(u8, &[u8])]) -> Vec<u8> {
    let mut out = Vec::new();
    for (tag, value) in fields {
        for part in value.chunks(255) {
            out.extend([*tag, part.len() as u8]);
            out.extend(part);
        }
    }
    out
}

pub(super) struct Fields(Vec<(u8, Vec<u8>)>);

impl Fields {
    pub(super) fn read(mut bytes: &[u8]) -> Self {
        let mut fields: Vec<(u8, Vec<u8>)> = Vec::new();
        while let [tag, length, rest @ ..] = bytes {
            let (value, rest) = rest.split_at(usize::from(*length).min(rest.len()));
            match fields.last_mut() {
                Some((last, whole)) if last == tag && whole.len() % 255 == 0 => {
                    whole.extend(value);
                }
                _ => fields.push((*tag, value.to_vec())),
            }
            bytes = rest;
        }
        Self(fields)
    }

    pub(super) fn get(&self, tag: u8) -> Result<&[u8], Failure> {
        self.0
            .iter()
            .find(|(key, _)| *key == tag)
            .map(|(_, value)| value.as_slice())
            .ok_or(Failure::Refused(470))
    }
}

/// Sends one step to `path` and reads the answer.
async fn step(
    rtsp: &mut Rtsp,
    path: &str,
    kind: &str,
    fields: &[(u8, &[u8])],
) -> Result<Fields, Failure> {
    let headers = [
        ("X-Apple-HKP", kind),
        ("Content-Type", "application/octet-stream"),
    ];
    let answer = rtsp.request("POST", path, &headers, &write(fields)).await?;
    let answer = Fields::read(&answer.body);
    match answer.get(tag::ERROR) {
        Ok([3 | 5, ..]) => Err(Failure::Lost(TIRED.into())),
        Ok([7, ..]) => Err(Failure::Refused(453)),
        Ok(_) => Err(Failure::Refused(470)),
        Err(_) => Ok(answer),
    }
}

pub(super) fn hash(parts: &[&[u8]]) -> [u8; 64] {
    let mut context = Context::new(&SHA512);
    for part in parts {
        context.update(part);
    }
    let mut out = [0; 64];
    out.copy_from_slice(context.finish().as_ref());
    out
}

/// A key drawn from what both sides know. `salt` and `info` tell what for.
pub(crate) fn derive(secret: &[u8], salt: &str, info: &str) -> [u8; 32] {
    let mut key = [0; 32];
    Salt::new(HKDF_SHA512, salt.as_bytes())
        .extract(secret)
        // Only the length of the key comes from the second hash.
        .expand(&[info.as_bytes()], HKDF_SHA256)
        .and_then(|okm| okm.fill(&mut key))
        .expect("a key of 32 bytes");
    key
}

fn random<const N: usize>() -> Result<[u8; N], Failure> {
    let mut bytes = [0; N];
    getrandom::fill(&mut bytes).map_err(|error| Failure::Lost(error.to_string()))?;
    Ok(bytes)
}

pub(super) fn wide(number: &BigUint) -> Vec<u8> {
    let bytes = number.to_bytes_be();
    [vec![0; WIDTH - bytes.len()], bytes].concat()
}

/// This side of a proof that both know the code (SRP-6a).
struct Proof {
    public: Vec<u8>,
    proof: [u8; 64],
    /// What the other side is to answer.
    answer: [u8; 64],
    key: [u8; 64],
}

impl Proof {
    fn new(code: &str, salt: &[u8], theirs: &[u8]) -> Result<Self, Failure> {
        loop {
            // Some leave out zeros in front and some do not, so there are
            // none where that can be chosen.
            if let Some(proof) = Self::with(&random::<32>()?, code, salt, theirs)? {
                return Ok(proof);
            }
        }
    }

    fn with(
        secret: &[u8; 32],
        code: &str,
        salt: &[u8],
        theirs: &[u8],
    ) -> Result<Option<Self>, Failure> {
        let prime = BigUint::parse_bytes(PRIME.as_bytes(), 16).expect("the prime");
        let base = BigUint::from(5_u8);
        let other = BigUint::from_bytes_be(theirs);
        if &other % &prime == BigUint::ZERO || other >= prime {
            return Err(Failure::Refused(470));
        }
        let number = |parts: &[&[u8]]| BigUint::from_bytes_be(&hash(parts));
        let secret = BigUint::from_bytes_be(secret);
        let ours = base.modpow(&secret, &prime);
        let public = ours.to_bytes_be();
        let factor = number(&[&wide(&prime), &wide(&base)]);
        let mix = number(&[&wide(&ours), &wide(&other)]);
        let login = hash(&[NAME, b":", code.as_bytes()]);
        let private = number(&[salt, &login]);
        let known = factor * base.modpow(&private, &prime) % &prime;
        let shared = (other.clone() + &prime - known) % &prime;
        let shared = shared
            .modpow(&(secret + mix * private), &prime)
            .to_bytes_be();
        if public.len() < WIDTH || shared.len() < WIDTH {
            return Ok(None);
        }
        let key = hash(&[&shared]);
        let (of_prime, of_base) = (hash(&[&wide(&prime)]), hash(&[&[5]]));
        let group: Vec<u8> = of_prime.iter().zip(of_base).map(|(a, b)| a ^ b).collect();
        let theirs = other.to_bytes_be();
        let proof = hash(&[&group, &hash(&[NAME]), salt, &public, &theirs, &key]);
        let answer = hash(&[&public, &proof, &key]);
        Ok(Some(Self {
            public,
            proof,
            answer,
            key,
        }))
    }
}

/// Shows that both know `code`, and returns the secret that comes of it.
async fn prove(rtsp: &mut Rtsp, code: &str, passing: bool) -> Result<[u8; 64], Failure> {
    let path = "/pair-setup";
    let kind = if passing { "4" } else { "3" };
    let mut first: Vec<(u8, &[u8])> = vec![(tag::METHOD, &[0]), (tag::STATE, &[1])];
    if passing {
        first.push((tag::FLAGS, &[0x10]));
    }
    let answer = step(rtsp, path, kind, &first).await?;
    let (salt, theirs) = (
        answer.get(tag::SALT)?.to_vec(),
        answer.get(tag::PUBLIC_KEY)?.to_vec(),
    );
    let code = code.to_owned();
    // Large numbers take a phone a moment.
    let ours = tokio::task::spawn_blocking(move || Proof::new(&code, &salt, &theirs))
        .await
        .map_err(|error| Failure::Lost(error.to_string()))??;
    let second: [(u8, &[u8]); 3] = [
        (tag::STATE, &[3]),
        (tag::PUBLIC_KEY, &ours.public),
        (tag::PROOF, &ours.proof),
    ];
    let answer = step(rtsp, path, kind, &second).await?;
    if answer.get(tag::PROOF)? != ours.answer {
        return Err(Failure::Refused(470));
    }
    Ok(ours.key)
}

/// A pairing for this connection only.
pub(crate) async fn pass(rtsp: &mut Rtsp, code: &str) -> Result<Vec<u8>, Failure> {
    prove(rtsp, code, true).await.map(|key| key.to_vec())
}

/// Has the receiver show a code.
pub(crate) async fn show_code(rtsp: &mut Rtsp) -> Result<(), Failure> {
    let headers = [("X-Apple-HKP", "3")];
    rtsp.request("POST", "/pair-pin-start", &headers, &[])
        .await
        .map(drop)
}

/// A pairing that lasts: who this app is to the receiver, and the receiver
/// to this app.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct Pairing {
    id: Vec<u8>,
    seed: [u8; 32],
    their_id: Vec<u8>,
    their_key: Vec<u8>,
}

impl Pairing {
    pub(crate) fn read(text: &str) -> Option<Self> {
        let hex = |text: &str| -> Option<Vec<u8>> {
            (0..text.len())
                .step_by(2)
                .map(|at| u8::from_str_radix(text.get(at..at + 2)?, 16).ok())
                .collect()
        };
        let parts: Vec<Vec<u8>> = text.split(':').map(hex).collect::<Option<_>>()?;
        let [id, seed, their_id, their_key] = <[Vec<u8>; 4]>::try_from(parts).ok()?;
        Some(Self {
            id,
            seed: seed.try_into().ok()?,
            their_id,
            their_key,
        })
    }

    pub(crate) fn write(&self) -> String {
        let hex = |bytes: &[u8]| -> String { bytes.iter().map(|b| format!("{b:02x}")).collect() };
        [&self.id, &self.seed[..], &self.their_id, &self.their_key]
            .map(hex)
            .join(":")
    }

    fn signer(&self) -> Ed25519KeyPair {
        Ed25519KeyPair::from_seed_unchecked(&self.seed).expect("a seed of 32 bytes")
    }
}

/// Pairs for good, with the `code` the receiver shows.
pub(crate) async fn pair(rtsp: &mut Rtsp, code: &str) -> Result<Pairing, Failure> {
    let key = prove(rtsp, code, false).await?;
    let id: String = random::<16>()?
        .iter()
        .enumerate()
        .map(|(at, byte)| {
            let dash = if matches!(at, 4 | 6 | 8 | 10) {
                "-"
            } else {
                ""
            };
            format!("{dash}{byte:02x}")
        })
        .collect();
    let mut pairing = Pairing {
        id: id.into_bytes(),
        seed: random()?,
        their_id: Vec::new(),
        their_key: Vec::new(),
    };
    let signer = pairing.signer();
    let public = signer.public_key().as_ref();
    let sign = derive(
        &key,
        "Pair-Setup-Controller-Sign-Salt",
        "Pair-Setup-Controller-Sign-Info",
    );
    let signature = signer.sign(&[&sign[..], &pairing.id, public].concat());
    let mut sealed = write(&[
        (tag::IDENTIFIER, &pairing.id),
        (tag::PUBLIC_KEY, public),
        (tag::SIGNATURE, signature.as_ref()),
    ]);
    let lock = Lock::new(&derive(
        &key,
        "Pair-Setup-Encrypt-Salt",
        "Pair-Setup-Encrypt-Info",
    ));
    lock.seal_as(*b"PS-Msg05", &[], &mut sealed);
    let fields: [(u8, &[u8]); 2] = [(tag::STATE, &[5]), (tag::SEALED, &sealed)];
    let answer = step(rtsp, "/pair-setup", "3", &fields).await?;
    // Only who knows the code can have sealed this, so its signature adds
    // nothing.
    let opened = lock
        .open_as(*b"PS-Msg06", &[], answer.get(tag::SEALED)?)
        .ok_or(Failure::Refused(470))?;
    let opened = Fields::read(&opened);
    pairing.their_id = opened.get(tag::IDENTIFIER)?.to_vec();
    pairing.their_key = opened.get(tag::PUBLIC_KEY)?.to_vec();
    Ok(pairing)
}

/// Greets a receiver paired with before, and returns the secret of this
/// connection.
pub(crate) async fn greet(rtsp: &mut Rtsp, pairing: &Pairing) -> Result<Vec<u8>, Failure> {
    let path = "/pair-verify";
    let refused = || Failure::Refused(470);
    let secret =
        EphemeralPrivateKey::generate(&X25519, &SystemRandom::new()).map_err(|_| refused())?;
    let public = secret.compute_public_key().map_err(|_| refused())?;
    let public = public.as_ref();
    let fields: [(u8, &[u8]); 2] = [(tag::STATE, &[1]), (tag::PUBLIC_KEY, public)];
    let answer = step(rtsp, path, "3", &fields).await?;
    let theirs = answer.get(tag::PUBLIC_KEY)?.to_vec();
    let peer = agreement::UnparsedPublicKey::new(&X25519, &theirs);
    let shared =
        agreement::agree_ephemeral(secret, &peer, <[u8]>::to_vec).map_err(|_| refused())?;
    let lock = Lock::new(&derive(
        &shared,
        "Pair-Verify-Encrypt-Salt",
        "Pair-Verify-Encrypt-Info",
    ));
    let opened = lock
        .open_as(*b"PV-Msg02", &[], answer.get(tag::SEALED)?)
        .ok_or_else(refused)?;
    let opened = Fields::read(&opened);
    let id = opened.get(tag::IDENTIFIER)?;
    let signed = [&theirs, id, public].concat();
    let known = UnparsedPublicKey::new(&ED25519, &pairing.their_key);
    if id != pairing.their_id || known.verify(&signed, opened.get(tag::SIGNATURE)?).is_err() {
        return Err(refused());
    }
    let signed = [public, &pairing.id, &theirs].concat();
    let signature = pairing.signer().sign(&signed);
    let mut sealed = write(&[
        (tag::IDENTIFIER, &pairing.id),
        (tag::SIGNATURE, signature.as_ref()),
    ]);
    lock.seal_as(*b"PV-Msg03", &[], &mut sealed);
    let fields: [(u8, &[u8]); 2] = [(tag::STATE, &[3]), (tag::SEALED, &sealed)];
    step(rtsp, path, "3", &fields).await?;
    Ok(shared)
}
