use std::io::{Read, Write};
use std::net::{TcpListener, TcpStream};
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};

use aes::cipher::{KeyIvInit, StreamCipher};

use super::*;

const SWEEP: &[u8] = include_bytes!("../tests/fixtures/sweep.ogg");
const KEY: [u8; 16] = *b"sixteen bytes ok";

fn go() -> Result<(), String> {
    Ok(())
}

/// A song as Spotify stores it: a page of its own, then the audio, closed
/// with `KEY`.
fn stored(audio: &[u8]) -> Vec<u8> {
    let mut file = b"OggS".to_vec();
    file.resize(167, 0x55);
    file.extend_from_slice(audio);
    let start = [
        0x72, 0xe0, 0x67, 0xfb, 0xdd, 0xcb, 0xcf, 0x77, 0xeb, 0xe8, 0xbc, 0x64, 0x3f, 0x63, 0x0d,
        0x93,
    ];
    ctr::Ctr128BE::<aes::Aes128>::new(&KEY.into(), &start.into()).apply_keystream(&mut file);
    file
}

#[derive(Default)]
struct Host {
    asked: AtomicUsize,
    expired: AtomicBool,
}

/// Serves parts of `file`; the address of it as text.
fn host(file: Vec<u8>) -> (String, Arc<Host>) {
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let address = format!("http://{}/song", listener.local_addr().unwrap());
    let host = Arc::new(Host::default());
    let (state, file) = (Arc::clone(&host), Arc::new(file));
    std::thread::spawn(move || {
        while let Ok((mut stream, _)) = listener.accept() {
            let (state, file) = (Arc::clone(&state), Arc::clone(&file));
            std::thread::spawn(move || {
                let mut head = Vec::new();
                let mut byte = [0];
                while !head.ends_with(b"\r\n\r\n") {
                    if stream.read(&mut byte).unwrap_or(0) == 0 {
                        return;
                    }
                    head.push(byte[0]);
                }
                state.asked.fetch_add(1, Ordering::SeqCst);
                if state.expired.load(Ordering::SeqCst) {
                    let _ = stream.write_all(
                        b"HTTP/1.1 403 Forbidden\r\nContent-Length: 0\r\nConnection: close\r\n\r\n",
                    );
                    return;
                }
                let head = String::from_utf8(head).unwrap().to_lowercase();
                let range = head.split_once("range: bytes=").unwrap().1;
                let (from, to) = range.lines().next().unwrap().split_once('-').unwrap();
                let from: usize = from.parse().unwrap();
                let to = to.parse::<usize>().unwrap().min(file.len() - 1);
                let _ = write!(
                    stream,
                    "HTTP/1.1 206 Partial Content\r\nContent-Length: {}\r\n\
                     Content-Range: bytes {from}-{to}/{}\r\nConnection: close\r\n\r\n",
                    to + 1 - from,
                    file.len()
                );
                let _ = stream.write_all(&file[from..=to]);
            });
        }
    });
    (address, host)
}

fn network() -> Arc<NetworkService> {
    let network = NetworkService::new().unwrap();
    network.set_allow_private_network(true);
    network
}

fn song(network: &Arc<NetworkService>, addresses: Vec<String>) -> Result<Song, Failure> {
    let session = network.native_media_session(Duration::from_secs(5));
    Song::open(session, addresses, KEY, &go)
}

fn request(address: &str, samples: bool) -> SongRequest {
    SongRequest {
        access: String::new(),
        device: String::new(),
        track: [3; 16],
        file: [7; 20],
        addresses: vec![address.into()],
        samples,
    }
}

/// The status, head and body `url` answers a request for `range` with.
fn read(url: &str, range: &str) -> (u16, String, Vec<u8>) {
    let (address, path) = url
        .strip_prefix("http://")
        .unwrap()
        .split_once('/')
        .unwrap();
    let mut stream = TcpStream::connect(address).unwrap();
    let range = match range {
        "" => String::new(),
        range => format!("Range: bytes={range}\r\n"),
    };
    write!(stream, "GET /{path} HTTP/1.1\r\nHost: a\r\n{range}\r\n").unwrap();
    let mut answer = Vec::new();
    stream.read_to_end(&mut answer).unwrap();
    let end = answer
        .windows(4)
        .position(|end| end == b"\r\n\r\n")
        .unwrap()
        + 4;
    let body = answer.split_off(end);
    let head = String::from_utf8(answer).unwrap();
    let status = head.split(' ').nth(1).unwrap().parse().unwrap();
    (status, head, body)
}

/// A long file, so that it takes several requests to read.
fn long() -> Vec<u8> {
    let mut audio = b"OggS".to_vec();
    audio.extend((0..900_000u32).map(|i| (i * 7 % 251) as u8));
    audio
}

#[test]
fn serves_the_audio_of_a_file() {
    let audio = long();
    let (address, host) = host(stored(&audio));
    let network = network();
    let server = Server::start().unwrap();
    let request = request(&address, false);
    let body = Body::File(Arc::new(song(&network, vec![address.clone()]).unwrap()));
    let open = server.add(&request, body).unwrap();
    assert_eq!((open.container, open.bytes), ("ogg", audio.len() as u64));

    let (status, head, body) = read(&open.url, "");
    assert_eq!(status, 200);
    assert!(head.contains("Content-Type: audio/ogg"));
    assert!(body == audio);
    let asked = host.asked.load(Ordering::SeqCst);
    assert_eq!(asked, 4, "each piece once");

    // Everything is there now, whatever part of it is asked for.
    let (status, head, body) = read(&open.url, "500000-500099");
    assert_eq!(status, 206);
    assert!(head.contains(&format!("bytes 500000-500099/{}", audio.len())));
    assert_eq!(body, audio[500_000..500_100]);
    assert_eq!(read(&open.url, "-10").2, audio[audio.len() - 10..]);
    assert_eq!(read(&open.url, "899990-").2, audio[899_990..]);
    assert_eq!(read(&open.url, "9999999-").0, 416);
    assert_eq!(host.asked.load(Ordering::SeqCst), asked);

    let stranger = open.url.replace(&open.url[24..40], "0123456789abcdef");
    assert_eq!(read(&stranger, "").0, 404);
}

#[test]
fn an_expired_address_is_told_and_replaced() {
    let audio = long();
    let (address, host_state) = host(stored(&audio));
    let network = network();
    let server = Server::start().unwrap();
    let request = request(&address, false);
    let opened = Arc::new(song(&network, vec![address.clone()]).unwrap());
    let open = server.add(&request, Body::File(opened)).unwrap();
    host_state.expired.store(true, Ordering::SeqCst);
    assert_eq!(read(&open.url, "600000-").0, 403);

    let (address, _) = host(stored(&audio));
    let mut again = request.clone();
    again.addresses = vec![address];
    assert_eq!(server.reopen(&again).unwrap(), Some(open.clone()));
    assert_eq!(read(&open.url, "600000-").2, audio[600_000..]);
}

#[test]
fn a_file_the_key_does_not_open_never_plays() {
    let network = network();
    let (address, _) = host(vec![1; 5000]);
    assert!(matches!(
        song(&network, vec![address]),
        Err(Failure::Unavailable(_))
    ));
    let (gone, state) = host(stored(SWEEP));
    state.expired.store(true, Ordering::SeqCst);
    assert!(matches!(
        song(&network, vec![gone.clone()]),
        Err(Failure::Expired)
    ));
    // Another address of the same file still works.
    let (address, _) = host(stored(SWEEP));
    assert!(song(&network, vec![gone, address]).is_ok());
}

#[test]
fn only_the_last_songs_stay_open() {
    let (address, _) = host(stored(SWEEP));
    let network = network();
    let server = Server::start().unwrap();
    let open = |file: u8| {
        let mut request = request(&address, false);
        request.file = [file; 20];
        let body = Body::File(Arc::new(song(&network, vec![address.clone()]).unwrap()));
        server.add(&request, body).unwrap()
    };
    let first = open(0);
    for file in 1..=4 {
        open(file);
    }
    assert_eq!(read(&first.url, "").0, 404);
    server.clear();
    assert!(server.reopen(&request(&address, false)).unwrap().is_none());
}

fn samples(bytes: &[u8]) -> Vec<i16> {
    let (pairs, _) = bytes.as_chunks::<2>();
    pairs.iter().map(|pair| i16::from_le_bytes(*pair)).collect()
}

#[test]
fn a_wave_is_the_same_from_any_place() {
    let (address, _) = host(stored(SWEEP));
    let network = network();
    let server = Server::start().unwrap();
    let wave = Wave::open(Arc::new(song(&network, vec![address.clone()]).unwrap())).unwrap();
    let open = server
        .add(&request(&address, true), Body::Wave(Arc::new(wave)))
        .unwrap();
    // Two channels with 16 bits. The file counts from 192, not from zero.
    let data = 528_192 * 4;
    assert_eq!((open.container, open.bytes), ("wav", 44 + data));
    let (status, head, whole) = read(&open.url, "");
    assert_eq!(status, 200);
    assert!(head.contains("Content-Type: audio/wav"));
    assert_eq!(whole.len() as u64, open.bytes);
    assert_eq!(
        (&whole[..4], &whole[8..16]),
        (&b"RIFF"[..], &b"WAVEfmt "[..])
    );
    assert_eq!(whole[24..28], 44100u32.to_le_bytes());
    assert_eq!(whole[40..44], (data as u32).to_le_bytes());

    // It is the tone it was made from.
    let sound = samples(&whole[44..]);
    for at in [0.51f64, 6.01, 11.51] {
        let frame = (at * 44100.0) as usize;
        let at = frame as f64 / 44100.0;
        let wave = (2.0 * std::f64::consts::PI * (200.0 + 200.0 * at) * at).sin() * 32768.0;
        for (channel, loud) in [0.3, 0.15].into_iter().enumerate() {
            let real = f64::from(sound[frame * 2 + channel]);
            let wanted = loud * wave;
            assert!(
                (real - wanted).abs() < 200.0,
                "{at} s: {real}, not {wanted}"
            );
        }
    }

    for from in [0, 1, 43, 44, 46, 1_000_001, 1_500_000, 2_112_800] {
        let (status, _, part) = read(&open.url, &format!("{from}-"));
        assert_eq!(status, 206);
        assert!(part == whole[from..], "from {from}");
    }
    assert_eq!(read(&open.url, "0-1").2, b"RI");
}

/// Speaks to Spotify itself, without an account: a wrong token has to be
/// refused, which it only is once everything before was right.
#[test]
#[ignore = "needs the internet"]
fn spotify_refuses_a_wrong_token() {
    let network = NetworkService::new().unwrap();
    let spotify = Spotify::new(&network).unwrap();
    let points = spotify.points(&go);
    assert!(points.len() > 1, "{points:?}");
    let error = Link::open(&points, "not-a-token", "0123456789abcdef").err();
    assert!(matches!(error, Some(Failure::SignIn)), "{error:?}");
}
