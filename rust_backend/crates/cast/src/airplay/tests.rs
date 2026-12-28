//! A session of AirPlay 2 against a small receiver that pairs, opens what
//! is sealed and keeps what it is sent.

use super::pairing::{Fields, PRIME, derive, hash, tag, wide, write};
use super::plist::{Value as List, map};
use super::rtsp::read_message;
use super::sealed::{Lock, Opener, Sealer};
use super::{Access, Door};
use crate::airplay_tests::{App, frames, song};
use crate::discovery::{Device, Kind};
use crate::session::Control;
use num_bigint::BigUint;
use ring::agreement::{self, EphemeralPrivateKey, UnparsedPublicKey, X25519};
use ring::rand::SystemRandom;
use ring::signature::{ED25519, Ed25519KeyPair, KeyPair, UnparsedPublicKey as Known};
use std::sync::{Arc, Mutex};
use std::time::Duration;
use tokio::io::BufReader;
use tokio::net::tcp::{OwnedReadHalf, OwnedWriteHalf};
use tokio::net::{TcpListener, TcpStream, UdpSocket};
use tokio::time;

const ID: &[u8] = b"AA:BB:CC:DD:EE:FF";

#[derive(Default)]
struct Kept {
    lines: Vec<String>,
    set_up: Vec<List>,
    /// Of the audio: what was sealed, and whether it began something new.
    audio: Vec<(bool, Vec<u8>)>,
    key: Vec<u8>,
    /// Who has been paired with, and their key.
    known: Vec<(Vec<u8>, Vec<u8>)>,
    agreed: usize,
}

struct Receiver {
    device: Device,
    kept: Arc<Mutex<Kept>>,
}

struct Line {
    reader: BufReader<Opener<OwnedReadHalf>>,
    writer: Sealer<OwnedWriteHalf>,
}

impl Line {
    fn new(stream: TcpStream, locks: Option<(Lock, Lock)>) -> Self {
        let (reader, writer) = stream.into_split();
        let (reading, writing) = locks.unzip();
        Self {
            reader: BufReader::new(Opener::new(reader, reading)),
            writer: Sealer {
                inner: writer,
                lock: writing,
            },
        }
    }

    async fn answer(&mut self, status: &str, sequence: &str, body: &[u8]) {
        let head = format!(
            "RTSP/1.0 {status}\r\nCSeq: {sequence}\r\nContent-Length: {}\r\n\r\n",
            body.len()
        );
        let message = [head.as_bytes(), body].concat();
        self.writer.send(&message).await.unwrap();
    }
}

/// The other side of a proof that both know the code.
struct Prover {
    code: &'static str,
    secret: BigUint,
    verifier: BigUint,
    public: Vec<u8>,
}

const SALT: [u8; 16] = [3; 16];

impl Prover {
    fn new(code: &'static str) -> Self {
        let (prime, base) = Self::group();
        let login = hash(&[b"Pair-Setup:", code.as_bytes()]);
        let private = BigUint::from_bytes_be(&hash(&[&SALT, &login]));
        let verifier = base.modpow(&private, &prime);
        let mut secret = BigUint::from(123_456_789_u64).pow(9);
        let factor = BigUint::from_bytes_be(&hash(&[&wide(&prime), &wide(&base)]));
        loop {
            let public = (&factor * &verifier + base.modpow(&secret, &prime)) % &prime;
            let public = public.to_bytes_be();
            if public.len() == 384 {
                return Self {
                    code,
                    secret,
                    verifier,
                    public,
                };
            }
            secret += 1_u8;
        }
    }

    fn group() -> (BigUint, BigUint) {
        let prime = BigUint::parse_bytes(PRIME.as_bytes(), 16).unwrap();
        (prime, BigUint::from(5_u8))
    }

    /// The answer to a right proof, and the key.
    fn check(&self, theirs: &[u8], proof: &[u8]) -> Option<([u8; 64], [u8; 64])> {
        let (prime, base) = Self::group();
        let mix = BigUint::from_bytes_be(&hash(&[theirs, &self.public]));
        let shared = BigUint::from_bytes_be(theirs) * self.verifier.modpow(&mix, &prime);
        let key = hash(&[&shared.modpow(&self.secret, &prime).to_bytes_be()]);
        let (first, second) = (hash(&[&wide(&prime)]), hash(&[&base.to_bytes_be()]));
        let group: Vec<u8> = first.iter().zip(second).map(|(a, b)| a ^ b).collect();
        let name = hash(&[b"Pair-Setup"]);
        let wanted = hash(&[&group, &name, &SALT, theirs, &self.public, &key]);
        (proof == wanted).then(|| (hash(&[theirs, proof, &key]), key))
    }
}

impl Receiver {
    /// One that takes `code`, and shows it where it is not the usual one.
    async fn new(code: &'static str, coded: bool) -> Self {
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let address = listener.local_addr().unwrap();
        let mut device = Device::new(
            Kind::Airplay,
            "airplay:A2",
            "Den",
            "",
            address.ip(),
            address.port(),
        );
        device.airplay.modern = true;
        device.airplay.coded = coded;
        let kept: Arc<Mutex<Kept>> = Arc::default();
        let of_all = Arc::clone(&kept);
        tokio::spawn(async move {
            while let Ok((stream, _)) = listener.accept().await {
                tokio::spawn(serve(Line::new(stream, None), code, Arc::clone(&of_all)));
            }
        });
        Self { device, kept }
    }

    fn count(&self, line: &str) -> usize {
        let kept = self.kept.lock().unwrap();
        kept.lines
            .iter()
            .filter(|kept| kept.starts_with(line))
            .count()
    }

    /// The payloads that came in, opened with the key that was agreed on.
    fn audio(&self) -> Vec<(bool, Vec<u8>)> {
        let kept = self.kept.lock().unwrap();
        let lock = Lock::new(kept.key[..].try_into().unwrap());
        kept.audio
            .iter()
            .map(|(first, packet)| {
                let (sealed, number) = packet.split_at(packet.len() - 8);
                let number = number.try_into().unwrap();
                let opened = lock.open_as(number, &sealed[4..12], &sealed[12..]);
                (*first, opened.expect("an honest packet"))
            })
            .collect()
    }
}

async fn serve(mut line: Line, code: &'static str, kept: Arc<Mutex<Kept>>) {
    let signer = Ed25519KeyPair::from_seed_unchecked(&[5; 32]).unwrap();
    let mut prover = None;
    let mut passing = false;
    let mut proven = [0; 64];
    let mut greeting: Option<(Vec<u8>, Vec<u8>, Vec<u8>)> = None;
    let (audio, control) = (
        UdpSocket::bind("127.0.0.1:0").await.unwrap(),
        UdpSocket::bind("127.0.0.1:0").await.unwrap(),
    );
    let ports = [&audio, &control].map(|socket| socket.local_addr().unwrap().port());
    let mut audio = Some(audio);
    while let Ok((first, request)) = read_message(&mut line.reader).await {
        let sequence = request.header("CSeq").unwrap().to_owned();
        let mut status = "200 OK";
        let mut secret = None;
        let mut body = Vec::new();
        kept.lock().unwrap().lines.push(first.clone());
        let fields = Fields::read(&request.body);
        let state = fields.get(tag::STATE).map_or(0, |state| state[0]);
        let wrong = write(&[(tag::STATE, &[state + 1]), (tag::ERROR, &[2])]);
        match (first.split(' ').nth(1).unwrap(), state) {
            ("/pair-setup", 1) => {
                passing = fields.get(tag::FLAGS).is_ok();
                let new = Prover::new(code);
                body = write(&[
                    (tag::STATE, &[2]),
                    (tag::SALT, &SALT),
                    (tag::PUBLIC_KEY, &new.public),
                ]);
                prover = Some(new);
            }
            ("/pair-setup", 3) => {
                let prover = prover.as_ref().unwrap();
                assert!(!prover.code.is_empty());
                let public = fields.get(tag::PUBLIC_KEY).unwrap();
                body = wrong;
                if let Some((answer, key)) = prover.check(public, fields.get(tag::PROOF).unwrap()) {
                    body = write(&[(tag::STATE, &[4]), (tag::PROOF, &answer)]);
                    proven = key;
                    secret = passing.then(|| key.to_vec());
                }
            }
            ("/pair-setup", 5) => {
                let key = |salt: &str, info: &str| derive(&proven, salt, info);
                let lock = Lock::new(&key("Pair-Setup-Encrypt-Salt", "Pair-Setup-Encrypt-Info"));
                let sealed = fields.get(tag::SEALED).unwrap();
                let opened = Fields::read(&lock.open_as(*b"PS-Msg05", &[], sealed).unwrap());
                let (id, public) = (
                    opened.get(tag::IDENTIFIER).unwrap(),
                    opened.get(tag::PUBLIC_KEY).unwrap(),
                );
                let sign = key(
                    "Pair-Setup-Controller-Sign-Salt",
                    "Pair-Setup-Controller-Sign-Info",
                );
                Known::new(&ED25519, public)
                    .verify(
                        &[&sign[..], id, public].concat(),
                        opened.get(tag::SIGNATURE).unwrap(),
                    )
                    .unwrap();
                let friend = (id.to_vec(), public.to_vec());
                kept.lock().unwrap().known.push(friend);
                let mut sealed = write(&[
                    (tag::IDENTIFIER, ID),
                    (tag::PUBLIC_KEY, signer.public_key().as_ref()),
                    (tag::SIGNATURE, &[0; 64]),
                ]);
                lock.seal_as(*b"PS-Msg06", &[], &mut sealed);
                body = write(&[(tag::STATE, &[6]), (tag::SEALED, &sealed)]);
            }
            ("/pair-verify", 1) => {
                let theirs = fields.get(tag::PUBLIC_KEY).unwrap().to_vec();
                let own = EphemeralPrivateKey::generate(&X25519, &SystemRandom::new()).unwrap();
                let public = own.compute_public_key().unwrap().as_ref().to_vec();
                let peer = UnparsedPublicKey::new(&X25519, &theirs);
                let shared = agreement::agree_ephemeral(own, &peer, <[u8]>::to_vec).unwrap();
                let signature = signer.sign(&[&public, ID, &theirs].concat());
                let mut sealed =
                    write(&[(tag::IDENTIFIER, ID), (tag::SIGNATURE, signature.as_ref())]);
                let lock = Lock::new(&derive(
                    &shared,
                    "Pair-Verify-Encrypt-Salt",
                    "Pair-Verify-Encrypt-Info",
                ));
                lock.seal_as(*b"PV-Msg02", &[], &mut sealed);
                body = write(&[
                    (tag::STATE, &[2]),
                    (tag::PUBLIC_KEY, &public),
                    (tag::SEALED, &sealed),
                ]);
                greeting = Some((shared, public, theirs));
            }
            ("/pair-verify", 3) => {
                let (shared, public, theirs) = greeting.take().unwrap();
                let lock = Lock::new(&derive(
                    &shared,
                    "Pair-Verify-Encrypt-Salt",
                    "Pair-Verify-Encrypt-Info",
                ));
                let sealed = fields.get(tag::SEALED).unwrap();
                let opened = Fields::read(&lock.open_as(*b"PV-Msg03", &[], sealed).unwrap());
                let id = opened.get(tag::IDENTIFIER).unwrap();
                let signature = opened.get(tag::SIGNATURE).unwrap();
                let signed = [&theirs, id, &public].concat();
                let honest = kept.lock().unwrap().known.iter().any(|(known, key)| {
                    known == id && Known::new(&ED25519, key).verify(&signed, signature).is_ok()
                });
                body = if honest {
                    secret = Some(shared);
                    write(&[(tag::STATE, &[4])])
                } else {
                    wrong
                };
            }
            ("/pair-pin-start", _) if code == "closed" => {
                status = "470 Connection Authorization Required";
            }
            ("/info", _) => {
                body = map([("initialVolume", List::Real(-15.0))]).encode();
            }
            _ if first.starts_with("SETUP") => {
                let asked = List::decode(&request.body).unwrap();
                body = if let Some(stream) = asked.get("streams") {
                    let stream = stream.first().unwrap();
                    let List::Data(key) = stream.get("shk").unwrap() else {
                        panic!("no key");
                    };
                    kept.lock().unwrap().key = key.clone();
                    tokio::spawn(listen(audio.take().unwrap(), Arc::clone(&kept)));
                    let ports = [
                        ("dataPort", u64::from(ports[0]).into()),
                        ("controlPort", u64::from(ports[1]).into()),
                    ];
                    map([("streams", List::List(vec![map(ports)]))]).encode()
                } else {
                    let door = TcpListener::bind("127.0.0.1:0").await.unwrap();
                    let port = door.local_addr().unwrap().port();
                    let key = secret_of(&line, &proven, &kept);
                    tokio::spawn(events(door, key, Arc::clone(&kept)));
                    map([("eventPort", u64::from(port).into())]).encode()
                };
                kept.lock().unwrap().set_up.push(asked);
            }
            _ => {}
        }
        line.answer(status, &sequence, &body).await;
        if let Some(secret) = secret {
            let key = |info| Lock::new(&derive(&secret, "Control-Salt", info));
            line.reader.get_mut().lock = Some(key("Control-Write-Encryption-Key"));
            line.writer.lock = Some(key("Control-Read-Encryption-Key"));
            proven = [0; 64];
            proven[..secret.len()].copy_from_slice(&secret);
        }
    }
}

/// The secret of this connection. A greeting leaves half as much.
fn secret_of(line: &Line, proven: &[u8; 64], kept: &Mutex<Kept>) -> Vec<u8> {
    assert!(line.writer.lock.is_some(), "a session needs a pairing");
    let greeted = !kept.lock().unwrap().known.is_empty();
    proven[..if greeted { 32 } else { 64 }].to_vec()
}

async fn listen(socket: UdpSocket, kept: Arc<Mutex<Kept>>) {
    let mut packet = [0; 2048];
    while let Ok(length) = socket.recv(&mut packet).await {
        let entry = (packet[1] == 0xe0, packet[..length].to_vec());
        kept.lock().unwrap().audio.push(entry);
    }
}

/// Says something on the other connection and waits for a yes.
async fn events(door: TcpListener, secret: Vec<u8>, kept: Arc<Mutex<Kept>>) {
    let (stream, _) = door.accept().await.unwrap();
    let key = |info| Lock::new(&derive(&secret, "Events-Salt", info));
    let locks = (
        key("Events-Read-Encryption-Key"),
        key("Events-Write-Encryption-Key"),
    );
    let mut line = Line::new(stream, Some(locks));
    for _ in 0..2 {
        let request = b"POST /command RTSP/1.0\r\nCSeq: 4\r\nContent-Length: 2\r\n\r\nab";
        line.writer.send(request).await.unwrap();
        let (first, answer) = read_message(&mut line.reader).await.unwrap();
        assert_eq!(first, "RTSP/1.0 200 OK");
        assert_eq!(answer.header("CSeq"), Some("4"));
        kept.lock().unwrap().agreed += 1;
    }
    // Stays open until the app leaves.
    assert!(read_message(&mut line.reader).await.is_err());
}

fn with(change: impl FnOnce(&mut Access)) -> Access {
    let mut access = Access::default();
    change(&mut access);
    access
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn a_homepod_plays_what_was_sealed_for_it() {
    let receiver = Receiver::new("3939", false).await;
    let mut app = App::open(&receiver.device, Access::default())
        .await
        .unwrap();
    assert_eq!(app.pairing, None);
    assert_eq!(app.snapshot()["volume"], 0.5);
    {
        let kept = receiver.kept.lock().unwrap();
        let [session, stream] = &kept.set_up[..] else {
            panic!("two steps")
        };
        assert_eq!(session.get("timingProtocol"), Some(&"NTP".into()));
        assert!(session.port("timingPort").is_some());
        let stream = stream.get("streams").unwrap().first().unwrap();
        assert_eq!(stream.get("audioFormat"), Some(&0x40000_u64.into()));
        assert!(stream.port("controlPort").is_some());
    }

    let song = song(4.0);
    app.load(&song).await.unwrap();
    app.remote.ask(Control::Play).await.unwrap();
    app.until("plays", |s| s["position"].as_i64() > Some(400))
        .await;
    app.remote.ask(Control::Pause).await.unwrap();
    time::sleep(Duration::from_millis(50)).await;
    let all = frames(&song);
    let sent = receiver.audio();
    assert!(sent[0].0 && !sent[1].0);
    let payloads = sent.iter().map(|(_, payload)| payload);
    assert!(payloads.eq(all.iter().take(sent.len())));

    // Going on sends some of it once more, under numbers of its own.
    app.remote.ask(Control::Play).await.unwrap();
    app.until("ends", |s| s["finished"] == true).await;
    let whole = receiver.audio();
    assert!(whole.len() > all.len());
    assert_eq!(whole.last().unwrap().1, *all.last().unwrap());
    assert!(receiver.count("POST /feedback") >= 1);
    assert_eq!(receiver.kept.lock().unwrap().agreed, 2);
    app.remote.ask(Control::Disconnect).await.unwrap();
    assert_eq!(receiver.count("TEARDOWN"), 1);
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn a_tv_shows_a_code_once() {
    for coded in [true, false] {
        let receiver = Receiver::new("4711", coded).await;
        let door = Door::default();
        let try_with = async |code: Option<&str>, pairing: Option<String>| {
            let access = with(|access| {
                access.code = code.map(str::to_owned);
                access.pairing = pairing;
                access.door = door.clone();
            });
            App::open(&receiver.device, access).await
        };
        let error = async |code| try_with(code, None).await.err().unwrap();
        assert_eq!(error(None).await, "AIRPLAY_CODE_REQUIRED");
        // A wrong one shows another.
        assert_eq!(error(Some("1234")).await, "AIRPLAY_CODE_REQUIRED");
        assert_eq!(receiver.count("POST /pair-pin-start"), 2);
        let app = try_with(Some("4711"), None).await.unwrap();
        let pairing = app.pairing.clone().unwrap();
        app.remote.ask(Control::Disconnect).await.unwrap();

        let app = try_with(None, Some(pairing.clone())).await.unwrap();
        assert_eq!(app.pairing, None);
        app.remote.ask(Control::Disconnect).await.unwrap();
        assert_eq!(receiver.count("POST /pair-pin-start"), 2);
        // Forgotten there, it is asked for again.
        receiver.kept.lock().unwrap().known.clear();
        let forgotten = try_with(None, Some(pairing)).await.err().unwrap();
        assert_eq!(forgotten, "AIRPLAY_CODE_REQUIRED");
    }
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn a_password_takes_the_place_of_the_code() {
    let mut receiver = Receiver::new("secret", false).await;
    receiver.device.airplay.locked = true;
    let open = async |password: Option<&str>| {
        let access = with(|access| access.password = password.map(str::to_owned));
        App::open(&receiver.device, access).await
    };
    for wrong in [None, Some("other")] {
        let error = open(wrong).await.err().unwrap();
        assert_eq!(error, "AIRPLAY_PASSWORD_REQUIRED");
    }
    open(Some("secret")).await.unwrap();
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn one_for_its_own_home_says_so() {
    let receiver = Receiver::new("closed", false).await;
    let error = App::open(&receiver.device, Access::default()).await;
    assert_eq!(error.err().unwrap(), "AIRPLAY_PAIRING_REQUIRED");
}
