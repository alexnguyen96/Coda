//! The audio file of a song, read and opened piece by piece as it plays.

use std::collections::{HashMap, HashSet};
use std::io::{self, Read, Seek, SeekFrom};
use std::sync::{Arc, Condvar, Mutex, MutexGuard, PoisonError};
use std::time::Duration;

use aes::cipher::{KeyIvInit, StreamCipher, StreamCipherSeek};
use mornye_network::NetworkSession;

use crate::link::Key;
use crate::{Failure, get};

/// Some six seconds of the best quality.
const PIECE: u64 = 256 << 10;
/// The page Spotify puts before the audio, which players do not know.
const FOREWORD: u64 = 167;
const START: [u8; 16] = [
    0x72, 0xe0, 0x67, 0xfb, 0xdd, 0xcb, 0xcf, 0x77, 0xeb, 0xe8, 0xbc, 0x64, 0x3f, 0x63, 0x0d, 0x93,
];
const REQUEST: Duration = Duration::from_secs(60);
const STALL: Duration = Duration::from_secs(12);
const WAITS: [Duration; 2] = [Duration::from_millis(400), Duration::from_secs(2)];

#[derive(Default)]
struct Pieces {
    read: HashMap<u64, Arc<[u8]>>,
    reading: HashSet<u64>,
}

pub(crate) struct Song {
    session: Arc<NetworkSession>,
    addresses: Mutex<Vec<String>>,
    key: Key,
    /// The length of the file, and where its audio starts.
    size: u64,
    start: u64,
    pieces: Mutex<Pieces>,
    changed: Condvar,
}

fn lock<T>(mutex: &Mutex<T>) -> MutexGuard<'_, T> {
    mutex.lock().unwrap_or_else(PoisonError::into_inner)
}

fn decrypt(key: &Key, from: u64, bytes: &mut [u8]) {
    let mut cipher = ctr::Ctr128BE::<aes::Aes128>::new(key.into(), &START.into());
    cipher.seek(from);
    cipher.apply_keystream(bytes);
}

/// The length of a whole file in the `Content-Range` of a part of it.
fn whole(range: &str) -> Option<u64> {
    range.rsplit_once('/')?.1.trim().parse().ok()
}

/// Reads the bytes `from..=to` of a file, with its length, from the first of
/// `addresses` that has them.
fn fetch(
    session: &NetworkSession,
    addresses: &[String],
    (from, to): (u64, u64),
    check: &dyn Fn() -> Result<(), String>,
) -> Result<(Vec<u8>, u64), Failure> {
    let mut last = Failure::Unavailable("no address".into());
    for wait in [None, Some(WAITS[0]), Some(WAITS[1])] {
        if let Some(wait) = wait {
            std::thread::sleep(wait);
        }
        let mut refused = 0;
        for address in addresses {
            check().map_err(|_| Failure::Cancelled)?;
            match fetch_one(session, address, (from, to), check) {
                Err(Failure::Expired) => refused += 1,
                Err(error) => last = error,
                done => return done,
            }
        }
        if refused == addresses.len() {
            return Err(Failure::Expired);
        }
    }
    Err(last)
}

fn fetch_one(
    session: &NetworkSession,
    address: &str,
    (from, to): (u64, u64),
    check: &dyn Fn() -> Result<(), String>,
) -> Result<(Vec<u8>, u64), Failure> {
    let unavailable = |error: String| Failure::Unavailable(error);
    let mut stream = session
        .open_stream(get(address, Some((from, to))), REQUEST, STALL, check)
        .map_err(unavailable)?;
    let header = |name: &str| {
        let headers = &stream.response.headers;
        headers
            .iter()
            .find(|(key, _)| key.eq_ignore_ascii_case(name))
            .and_then(|(_, values)| values.first().cloned())
    };
    let size = match stream.response.status {
        206 => header("content-range")
            .as_deref()
            .and_then(whole)
            .ok_or_else(|| unavailable("a part of unknown length".into()))?,
        401 | 403 | 404 | 410 => return Err(Failure::Expired),
        status => return Err(unavailable(format!("status {status}"))),
    };
    let wanted = to.min(size.saturating_sub(1)) + 1 - from;
    let mut bytes = Vec::with_capacity(wanted as usize);
    let mut buffer = vec![0; 32 << 10];
    while (bytes.len() as u64) < wanted {
        let count = stream.read(&mut buffer, check).map_err(unavailable)?;
        if count == 0 {
            return Err(unavailable("the file broke off".into()));
        }
        bytes.extend_from_slice(&buffer[..count]);
    }
    bytes.truncate(wanted as usize);
    Ok((bytes, size))
}

impl Song {
    pub(crate) fn open(
        session: Arc<NetworkSession>,
        addresses: Vec<String>,
        key: Key,
        check: &dyn Fn() -> Result<(), String>,
    ) -> Result<Self, Failure> {
        let (mut first, size) = fetch(&session, &addresses, (0, PIECE - 1), check)?;
        decrypt(&key, 0, &mut first);
        let audio_at = |at: u64| {
            first
                .get(at as usize..)
                .is_some_and(|b| b.starts_with(b"OggS"))
        };
        let start = [FOREWORD, 0]
            .into_iter()
            .find(|&at| audio_at(at))
            .ok_or_else(|| Failure::Unavailable("the key does not open the file".into()))?;
        let mut pieces = Pieces::default();
        pieces.read.insert(0, first.into());
        Ok(Self {
            session,
            addresses: Mutex::new(addresses),
            key,
            size,
            start,
            pieces: Mutex::new(pieces),
            changed: Condvar::new(),
        })
    }

    /// The length of the audio.
    pub(crate) fn len(&self) -> u64 {
        self.size - self.start
    }

    /// Reads on from other addresses of the same file.
    pub(crate) fn move_to(&self, addresses: Vec<String>) {
        *lock(&self.addresses) = addresses;
    }

    fn piece(&self, index: u64) -> Result<Arc<[u8]>, Failure> {
        let mut pieces = lock(&self.pieces);
        loop {
            if let Some(piece) = pieces.read.get(&index) {
                return Ok(Arc::clone(piece));
            }
            if pieces.reading.insert(index) {
                break;
            }
            pieces = self
                .changed
                .wait(pieces)
                .unwrap_or_else(PoisonError::into_inner);
        }
        drop(pieces);
        let read = self.load(index);
        let mut pieces = lock(&self.pieces);
        pieces.reading.remove(&index);
        if let Ok(piece) = &read {
            pieces.read.insert(index, Arc::clone(piece));
        }
        drop(pieces);
        self.changed.notify_all();
        read
    }

    fn load(&self, index: u64) -> Result<Arc<[u8]>, Failure> {
        let from = index * PIECE;
        let range = (from, (from + PIECE).min(self.size) - 1);
        let addresses = lock(&self.addresses).clone();
        let (mut bytes, size) = fetch(&self.session, &addresses, range, &|| Ok(()))?;
        if size != self.size {
            return Err(Failure::Unavailable("another file came".into()));
        }
        decrypt(&self.key, from, &mut bytes);
        Ok(bytes.into())
    }

    /// Reads the piece after `index` before it is asked for.
    fn read_ahead(self: &Arc<Self>, index: u64) {
        let next = index + 1;
        if next * PIECE >= self.size {
            return;
        }
        {
            let pieces = lock(&self.pieces);
            if pieces.read.contains_key(&next) || pieces.reading.contains(&next) {
                return;
            }
        }
        let song = Arc::clone(self);
        let _ = std::thread::Builder::new()
            .name("spotify-ahead".into())
            .spawn(move || song.piece(next));
    }
}

/// Reads the audio of a song from any place in it.
pub(crate) struct Reader {
    song: Arc<Song>,
    at: u64,
}

impl Reader {
    pub(crate) fn new(song: Arc<Song>, at: u64) -> Self {
        Self { song, at }
    }
}

impl Read for Reader {
    fn read(&mut self, buffer: &mut [u8]) -> io::Result<usize> {
        let at = self.song.start + self.at;
        if at >= self.song.size || buffer.is_empty() {
            return Ok(0);
        }
        let index = at / PIECE;
        let piece = self.song.piece(index).map_err(|failure| {
            let kind = match failure {
                Failure::Expired => io::ErrorKind::PermissionDenied,
                _ => io::ErrorKind::Other,
            };
            io::Error::new(kind, failure)
        })?;
        self.song.read_ahead(index);
        let rest = piece.get((at % PIECE) as usize..).unwrap_or_default();
        let count = rest.len().min(buffer.len());
        buffer[..count].copy_from_slice(&rest[..count]);
        self.at += count as u64;
        Ok(count)
    }
}

impl Seek for Reader {
    fn seek(&mut self, to: SeekFrom) -> io::Result<u64> {
        let at = match to {
            SeekFrom::Start(at) => Some(at),
            SeekFrom::End(by) => self.song.len().checked_add_signed(by),
            SeekFrom::Current(by) => self.at.checked_add_signed(by),
        };
        self.at = at.ok_or_else(|| io::Error::from(io::ErrorKind::InvalidInput))?;
        Ok(self.at)
    }
}

impl symphonia_core::io::MediaSource for Reader {
    fn is_seekable(&self) -> bool {
        true
    }

    fn byte_len(&self) -> Option<u64> {
        Some(self.song.len())
    }
}
