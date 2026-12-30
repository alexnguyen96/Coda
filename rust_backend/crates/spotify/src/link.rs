//! The connection of an account to an access point, which hands out the keys
//! of the songs that account may play.
//!
//! Spotify documents none of this. Messages, numbers and the server's key are
//! those librespot (https://github.com/librespot-org/librespot, MIT) has
//! written down.

use std::collections::HashMap;
use std::io::{self, Read, Write};
use std::net::{Shutdown, TcpStream, ToSocketAddrs};
use std::sync::atomic::{AtomicU32, Ordering};
use std::sync::{Arc, Condvar, Mutex, MutexGuard, PoisonError};
use std::time::{Duration, Instant};

use hmac::{Hmac, KeyInit, Mac};
use num_bigint::BigUint;
use sha1::Sha1;
use shannon::Shannon;

use crate::Failure;
use crate::wire::{Writer, bytes_at, number_in};

pub(crate) type Key = [u8; 16];

const CONNECT: Duration = Duration::from_secs(5);
/// The server pings every two minutes; a line this quiet is dead.
const SILENCE: Duration = Duration::from_secs(200);
/// A connection nobody has asked for a key this long is given up.
const IDLE: Duration = Duration::from_secs(15 * 60);
const KEY: Duration = Duration::from_secs(6);
/// How long the account's plan may take to arrive after the welcome.
const PLAN: Duration = Duration::from_secs(2);

/// The release of Spotify's app this speaks like; an old one is turned away.
const RELEASE: u64 = 124_200_290;
const LINUX_ARM: u64 = 0x11;
const CPU_ARM: u64 = 5;
const OS_LINUX: u64 = 5;
const TOKEN: u64 = 3;

mod packet {
    pub(super) const PING: u8 = 0x04;
    pub(super) const REQUEST_KEY: u8 = 0x0c;
    pub(super) const KEY: u8 = 0x0d;
    pub(super) const KEY_ERROR: u8 = 0x0e;
    pub(super) const PONG: u8 = 0x49;
    pub(super) const PRODUCT: u8 = 0x50;
    pub(super) const LOGIN: u8 = 0xab;
    pub(super) const WELCOME: u8 = 0xac;
    pub(super) const LOGIN_FAILED: u8 = 0xad;
}

/// Signs what every access point sends, so nobody else can pose as one.
const SERVER_KEY: [u8; 256] = [
    0xac, 0xe0, 0x46, 0x0b, 0xff, 0xc2, 0x30, 0xaf, 0xf4, 0x6b, 0xfe, 0xc3, 0xbf, 0xbf, 0x86, 0x3d,
    0xa1, 0x91, 0xc6, 0xcc, 0x33, 0x6c, 0x93, 0xa1, 0x4f, 0xb3, 0xb0, 0x16, 0x12, 0xac, 0xac, 0x6a,
    0xf1, 0x80, 0xe7, 0xf6, 0x14, 0xd9, 0x42, 0x9d, 0xbe, 0x2e, 0x34, 0x66, 0x43, 0xe3, 0x62, 0xd2,
    0x32, 0x7a, 0x1a, 0x0d, 0x92, 0x3b, 0xae, 0xdd, 0x14, 0x02, 0xb1, 0x81, 0x55, 0x05, 0x61, 0x04,
    0xd5, 0x2c, 0x96, 0xa4, 0x4c, 0x1e, 0xcc, 0x02, 0x4a, 0xd4, 0xb2, 0x0c, 0x00, 0x1f, 0x17, 0xed,
    0xc2, 0x2f, 0xc4, 0x35, 0x21, 0xc8, 0xf0, 0xcb, 0xae, 0xd2, 0xad, 0xd7, 0x2b, 0x0f, 0x9d, 0xb3,
    0xc5, 0x32, 0x1a, 0x2a, 0xfe, 0x59, 0xf3, 0x5a, 0x0d, 0xac, 0x68, 0xf1, 0xfa, 0x62, 0x1e, 0xfb,
    0x2c, 0x8d, 0x0c, 0xb7, 0x39, 0x2d, 0x92, 0x47, 0xe3, 0xd7, 0x35, 0x1a, 0x6d, 0xbd, 0x24, 0xc2,
    0xae, 0x25, 0x5b, 0x88, 0xff, 0xab, 0x73, 0x29, 0x8a, 0x0b, 0xcc, 0xcd, 0x0c, 0x58, 0x67, 0x31,
    0x89, 0xe8, 0xbd, 0x34, 0x80, 0x78, 0x4a, 0x5f, 0xc9, 0x6b, 0x89, 0x9d, 0x95, 0x6b, 0xfc, 0x86,
    0xd7, 0x4f, 0x33, 0xa6, 0x78, 0x17, 0x96, 0xc9, 0xc3, 0x2d, 0x0d, 0x32, 0xa5, 0xab, 0xcd, 0x05,
    0x27, 0xe2, 0xf7, 0x10, 0xa3, 0x96, 0x13, 0xc4, 0x2f, 0x99, 0xc0, 0x27, 0xbf, 0xed, 0x04, 0x9c,
    0x3c, 0x27, 0x58, 0x04, 0xb6, 0xb2, 0x19, 0xf9, 0xc1, 0x2f, 0x02, 0xe9, 0x48, 0x63, 0xec, 0xa1,
    0xb6, 0x42, 0xa0, 0x9d, 0x48, 0x25, 0xf8, 0xb3, 0x9d, 0xd0, 0xe8, 0x6a, 0xf9, 0x48, 0x4d, 0xa1,
    0xc2, 0xba, 0x86, 0x30, 0x42, 0xea, 0x9d, 0xb3, 0x08, 0x6c, 0x19, 0x0e, 0x48, 0xb3, 0x9d, 0x66,
    0xeb, 0x00, 0x06, 0xa2, 0x5a, 0xee, 0xa1, 0x1b, 0x13, 0x87, 0x3c, 0xd7, 0x19, 0xe6, 0x55, 0xbd,
];

pub(crate) const PRIME: [u8; 96] = [
    0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xc9, 0x0f, 0xda, 0xa2, 0x21, 0x68, 0xc2, 0x34,
    0xc4, 0xc6, 0x62, 0x8b, 0x80, 0xdc, 0x1c, 0xd1, 0x29, 0x02, 0x4e, 0x08, 0x8a, 0x67, 0xcc, 0x74,
    0x02, 0x0b, 0xbe, 0xa6, 0x3b, 0x13, 0x9b, 0x22, 0x51, 0x4a, 0x08, 0x79, 0x8e, 0x34, 0x04, 0xdd,
    0xef, 0x95, 0x19, 0xb3, 0xcd, 0x3a, 0x43, 0x1b, 0x30, 0x2b, 0x0a, 0x6d, 0xf2, 0x5f, 0x14, 0x37,
    0x4f, 0xe1, 0x35, 0x6d, 0x6d, 0x51, 0xc2, 0x45, 0xe4, 0x85, 0xb5, 0x76, 0x62, 0x5e, 0x7e, 0xc6,
    0xf4, 0x4c, 0x42, 0xe9, 0xa6, 0x3a, 0x36, 0x20, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff,
];

fn lock<T>(mutex: &Mutex<T>) -> MutexGuard<'_, T> {
    mutex.lock().unwrap_or_else(PoisonError::into_inner)
}

fn broken(message: &str) -> io::Error {
    io::Error::new(io::ErrorKind::InvalidData, message)
}

/// Whether an access point signed `message`.
fn signed_by_server(message: &[u8], signature: &[u8]) -> bool {
    ring::signature::RsaPublicKeyComponents {
        n: &SERVER_KEY[..],
        e: &[1, 0, 1][..],
    }
    .verify(
        &ring::signature::RSA_PKCS1_2048_8192_SHA1_FOR_LEGACY_USE_ONLY,
        message,
        signature,
    )
    .is_ok()
}

pub(crate) fn mac(key: &[u8], parts: &[&[u8]]) -> [u8; 20] {
    let mut mac = Hmac::<Sha1>::new_from_slice(key).expect("HMAC takes any key");
    for part in parts {
        mac.update(part);
    }
    mac.finalize().into_bytes().into()
}

/// The answer that proves both sides share `secret`, and the keys the client
/// writes and reads with. `talk` is all that was said before.
fn session_keys(secret: &[u8], talk: &[u8]) -> ([u8; 20], [u8; 32], [u8; 32]) {
    let data: Vec<u8> = (1..=5).flat_map(|i| mac(secret, &[talk, &[i]])).collect();
    (
        mac(&data[..20], &[talk]),
        data[20..52].try_into().expect("32 bytes"),
        data[52..84].try_into().expect("32 bytes"),
    )
}

fn read_plain(stream: &mut impl Read, talk: &mut Vec<u8>) -> io::Result<Vec<u8>> {
    let mut head = [0; 4];
    stream.read_exact(&mut head)?;
    let size = u32::from_be_bytes(head) as usize;
    if !(4..=1 << 16).contains(&size) {
        return Err(broken("not an access point"));
    }
    let mut body = vec![0; size - 4];
    stream.read_exact(&mut body)?;
    talk.extend_from_slice(&head);
    talk.extend_from_slice(&body);
    Ok(body)
}

/// Agrees on keys with the server at the other end of `stream`.
fn shake_hands(
    stream: &mut (impl Read + Write),
    trusted: impl Fn(&[u8], &[u8]) -> bool,
) -> io::Result<(Sender, Receiver)> {
    let mut random = [0; 95 + 16];
    getrandom::fill(&mut random).map_err(io::Error::other)?;
    let (secret, nonce) = random.split_at(95);
    let secret = BigUint::from_bytes_be(secret);
    let prime = BigUint::from_bytes_be(&PRIME);
    let public = BigUint::from(2u8).modpow(&secret, &prime).to_bytes_be();

    let hello = Writer::default()
        .message(
            10,
            Writer::default()
                .number(10, 0)
                .number(20, 0)
                .number(30, LINUX_ARM)
                .number(40, RELEASE),
        )
        .number(30, 0)
        .message(
            50,
            Writer::default().message(10, Writer::default().bytes(10, public).number(20, 1)),
        )
        .bytes(60, nonce)
        .bytes(70, [0x1e])
        .finish();
    let mut talk = vec![0, 4];
    talk.extend_from_slice(&(hello.len() as u32 + 6).to_be_bytes());
    talk.extend_from_slice(&hello);
    stream.write_all(&talk)?;

    let answer = read_plain(stream, &mut talk)?;
    let challenge = bytes_at(&answer, &[10, 10, 10])
        .ok_or_else(|| broken("the access point refused the connection"))?;
    let theirs = bytes_at(challenge, &[10]).unwrap_or_default();
    let signature = bytes_at(challenge, &[30]).unwrap_or_default();
    if !trusted(theirs, signature) {
        return Err(broken("the access point is not Spotify's"));
    }
    let shared = BigUint::from_bytes_be(theirs)
        .modpow(&secret, &prime)
        .to_bytes_be();
    let (proof, send, receive) = session_keys(&shared, &talk);
    let answer = Writer::default()
        .message(
            10,
            Writer::default().message(10, Writer::default().bytes(10, proof)),
        )
        .message(20, Writer::default())
        .message(30, Writer::default())
        .finish();
    let mut packet = (answer.len() as u32 + 4).to_be_bytes().to_vec();
    packet.extend_from_slice(&answer);
    stream.write_all(&packet)?;
    Ok((Sender::new(&send), Receiver::new(&receive)))
}

struct Sender {
    cipher: Shannon,
    count: u32,
}

impl Sender {
    fn new(key: &[u8]) -> Self {
        Self {
            cipher: Shannon::new(key),
            count: 0,
        }
    }

    fn send(&mut self, stream: &mut impl Write, kind: u8, payload: &[u8]) -> io::Result<()> {
        let size = u16::try_from(payload.len()).map_err(|_| broken("packet too long"))?;
        let mut packet = vec![kind];
        packet.extend_from_slice(&size.to_be_bytes());
        packet.extend_from_slice(payload);
        self.cipher.nonce_u32(self.count);
        self.count = self.count.wrapping_add(1);
        self.cipher.encrypt(&mut packet);
        let mut mac = [0; 4];
        self.cipher.finish(&mut mac);
        packet.extend_from_slice(&mac);
        stream.write_all(&packet)
    }
}

struct Receiver {
    cipher: Shannon,
    count: u32,
}

impl Receiver {
    fn new(key: &[u8]) -> Self {
        Self {
            cipher: Shannon::new(key),
            count: 0,
        }
    }

    fn receive(&mut self, stream: &mut impl Read) -> io::Result<(u8, Vec<u8>)> {
        let mut head = [0; 3];
        stream.read_exact(&mut head)?;
        self.cipher.nonce_u32(self.count);
        self.count = self.count.wrapping_add(1);
        self.cipher.decrypt(&mut head);
        let size = usize::from(u16::from_be_bytes([head[1], head[2]]));
        let mut payload = vec![0; size + 4];
        stream.read_exact(&mut payload)?;
        let mac = payload.split_off(size);
        self.cipher.decrypt(&mut payload);
        self.cipher.check_mac(&mac)?;
        Ok((head[0], payload))
    }
}

#[derive(Default)]
struct State {
    /// The keys asked for, with their answers.
    keys: HashMap<u32, Option<Result<Key, u16>>>,
    /// The account's plan, as in `premium` or `free`.
    plan: Option<String>,
    closed: bool,
    used: Option<Instant>,
}

struct Shared {
    out: Mutex<(TcpStream, Sender)>,
    state: Mutex<State>,
    changed: Condvar,
}

impl Shared {
    fn send(&self, kind: u8, payload: &[u8]) -> io::Result<()> {
        let (stream, sender) = &mut *lock(&self.out);
        sender.send(stream, kind, payload)
    }

    /// Handles what the server sends until the line ends.
    fn listen(&self, mut stream: TcpStream, mut receiver: Receiver) {
        while let Ok((kind, payload)) = receiver.receive(&mut stream) {
            if !self.handle(kind, &payload) {
                break;
            }
        }
        let _ = stream.shutdown(Shutdown::Both);
        lock(&self.state).closed = true;
        self.changed.notify_all();
    }

    fn handle(&self, kind: u8, payload: &[u8]) -> bool {
        let mut state = lock(&self.state);
        match kind {
            packet::PING => {
                if state.used.is_none_or(|used| used.elapsed() > IDLE) {
                    return false;
                }
                drop(state);
                return self.send(packet::PONG, &[0; 4]).is_ok();
            }
            packet::PRODUCT => state.plan = Some(plan_in(payload)),
            packet::KEY | packet::KEY_ERROR => {
                let Some((id, rest)) = payload.split_first_chunk::<4>() else {
                    return true;
                };
                let answer = match (kind, rest) {
                    (packet::KEY, rest) if rest.len() == 16 => {
                        Ok(rest.try_into().expect("16 bytes"))
                    }
                    (_, &[high, low, ..]) => Err(u16::from_be_bytes([high, low])),
                    _ => Err(0),
                };
                // Nobody waits any more for one that is not there.
                if let Some(slot) = state.keys.get_mut(&u32::from_be_bytes(*id)) {
                    *slot = Some(answer);
                }
            }
            _ => return true,
        }
        drop(state);
        self.changed.notify_all();
        true
    }
}

/// The plan in the description of the account's product, a short XML text.
fn plan_in(product: &[u8]) -> String {
    let text = String::from_utf8_lossy(product);
    text.split_once("<type>")
        .and_then(|(_, rest)| rest.split_once("</type>"))
        .map(|(plan, _)| plan.trim().to_ascii_lowercase())
        .unwrap_or_default()
}

/// What signs the account in again without a password.
pub(crate) struct Stored {
    pub(crate) kind: u64,
    pub(crate) data: Vec<u8>,
}

/// A signed-in account.
pub(crate) struct Link {
    shared: Arc<Shared>,
    next: AtomicU32,
    pub(crate) stored: Option<Stored>,
}

impl Link {
    /// Signs in with an `access` token at the first of `points` that takes
    /// the connection.
    pub(crate) fn open(points: &[String], access: &str, device: &str) -> Result<Self, Failure> {
        Self::open_trusting(points, access, device, signed_by_server)
    }

    fn open_trusting(
        points: &[String],
        access: &str,
        device: &str,
        trusted: impl Fn(&[u8], &[u8]) -> bool,
    ) -> Result<Self, Failure> {
        let mut last = Failure::Unavailable("no access point".into());
        for point in points {
            match Self::sign_in(point, access, device, &trusted) {
                Err(Failure::Unavailable(error)) => last = Failure::Unavailable(error),
                done => return done,
            }
        }
        Err(last)
    }

    fn sign_in(
        point: &str,
        access: &str,
        device: &str,
        trusted: impl Fn(&[u8], &[u8]) -> bool,
    ) -> Result<Self, Failure> {
        let address = point
            .to_socket_addrs()?
            .next()
            .ok_or_else(|| Failure::Unavailable(format!("{point} has no address")))?;
        let mut stream = TcpStream::connect_timeout(&address, CONNECT)?;
        stream.set_nodelay(true)?;
        stream.set_read_timeout(Some(CONNECT))?;
        stream.set_write_timeout(Some(CONNECT))?;
        let (mut sender, mut receiver) = shake_hands(&mut stream, trusted)?;
        let login = Writer::default()
            .message(10, Writer::default().number(20, TOKEN).bytes(30, access))
            .message(
                50,
                Writer::default()
                    .number(10, CPU_ARM)
                    .number(60, OS_LINUX)
                    .bytes(90, "Coda")
                    .bytes(100, device),
            )
            .bytes(70, "Coda")
            .finish();
        sender.send(&mut stream, packet::LOGIN, &login)?;
        let mut state = State::default();
        // Other packets can come before the answer.
        for _ in 0..8 {
            let (kind, payload) = receiver.receive(&mut stream)?;
            match kind {
                packet::WELCOME => {
                    stream.set_read_timeout(Some(SILENCE))?;
                    state.used = Some(Instant::now());
                    let reading = stream.try_clone()?;
                    let shared = Arc::new(Shared {
                        out: Mutex::new((stream, sender)),
                        state: Mutex::new(state),
                        changed: Condvar::new(),
                    });
                    let listener = Arc::clone(&shared);
                    std::thread::Builder::new()
                        .name("spotify-link".into())
                        .spawn(move || listener.listen(reading, receiver))?;
                    return Ok(Self {
                        shared,
                        next: AtomicU32::new(0),
                        stored: bytes_at(&payload, &[40]).map(|data| Stored {
                            kind: number_in(&payload, 30).unwrap_or(1),
                            data: data.to_vec(),
                        }),
                    });
                }
                packet::LOGIN_FAILED => return Err(login_failure(&payload)),
                packet::PRODUCT => state.plan = Some(plan_in(&payload)),
                _ => {}
            }
        }
        Err(Failure::Unavailable("no answer to the sign-in".into()))
    }

    pub(crate) fn is_open(&self) -> bool {
        !lock(&self.shared.state).closed
    }

    /// Waits until `ready` gives something, the line ends, or `within` ends.
    fn wait<T>(
        &self,
        within: Duration,
        check: &dyn Fn() -> Result<(), String>,
        mut ready: impl FnMut(&mut State) -> Option<T>,
    ) -> Result<Option<T>, Failure> {
        let start = Instant::now();
        let mut state = lock(&self.shared.state);
        loop {
            if let Some(done) = ready(&mut state) {
                return Ok(Some(done));
            }
            check().map_err(|_| Failure::Cancelled)?;
            if state.closed {
                return Err(Failure::Unavailable("the connection ended".into()));
            }
            if start.elapsed() >= within {
                return Ok(None);
            }
            state = self
                .shared
                .changed
                .wait_timeout(state, Duration::from_millis(100))
                .unwrap_or_else(PoisonError::into_inner)
                .0;
        }
    }

    /// The key of `file`, the audio of `track`, for an account that pays.
    pub(crate) fn key(
        &self,
        track: &[u8; 16],
        file: &[u8; 20],
        check: &dyn Fn() -> Result<(), String>,
    ) -> Result<Key, Failure> {
        lock(&self.shared.state).used = Some(Instant::now());
        let plan = self.wait(PLAN, check, |state| state.plan.clone())?;
        if plan.is_some_and(|plan| !plan.is_empty() && plan != "premium") {
            return Err(Failure::Premium);
        }
        let id = self.next.fetch_add(1, Ordering::Relaxed);
        lock(&self.shared.state).keys.insert(id, None);
        let mut request = Vec::with_capacity(42);
        request.extend_from_slice(file);
        request.extend_from_slice(track);
        request.extend_from_slice(&id.to_be_bytes());
        request.extend_from_slice(&[0; 2]);
        let answer = self
            .shared
            .send(packet::REQUEST_KEY, &request)
            .map_err(Failure::from)
            .and_then(|()| self.wait(KEY, check, |state| state.keys.get(&id).copied().flatten()));
        lock(&self.shared.state).keys.remove(&id);
        match answer? {
            Some(Ok(key)) => Ok(key),
            Some(Err(2)) => Err(Failure::RateLimited),
            Some(Err(_)) => Err(Failure::Refused),
            None => Err(Failure::Unavailable("no answer for the key".into())),
        }
    }
}

impl Drop for Link {
    fn drop(&mut self) {
        let _ = lock(&self.shared.out).0.shutdown(Shutdown::Both);
    }
}

fn login_failure(payload: &[u8]) -> Failure {
    match number_in(payload, 10) {
        Some(0x0b) => Failure::Premium,
        Some(0x0c..=0x0f) => Failure::SignIn,
        // Another access point can still take the account.
        code => Failure::Unavailable(format!("sign-in failed with code {code:?}")),
    }
}

#[cfg(test)]
#[path = "link_tests.rs"]
mod tests;
