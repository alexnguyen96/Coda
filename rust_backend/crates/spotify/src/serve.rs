//! Hands open songs to the app over HTTP, on this device only.

use std::io::{self, Read, Write};
use std::net::{Ipv4Addr, SocketAddr, TcpListener, TcpStream};
use std::sync::{Arc, Mutex, MutexGuard, PoisonError};
use std::time::Duration;

use crate::song::{Reader, Song};
use crate::wave::Wave;
use crate::{Failure, OpenSong, SongRequest};

/// The song playing, the two after it, and the one before.
const KEPT: usize = 4;
const LONGEST_HEAD: usize = 8 << 10;

#[derive(Clone)]
pub(crate) enum Body {
    File(Arc<Song>),
    Wave(Arc<Wave>),
}

impl Body {
    fn len(&self) -> u64 {
        match self {
            Self::File(song) => song.len(),
            Self::Wave(wave) => wave.len(),
        }
    }

    fn song(&self) -> &Song {
        match self {
            Self::File(song) => song,
            Self::Wave(wave) => wave.song(),
        }
    }

    fn container(&self) -> &'static str {
        match self {
            Self::File(_) => "ogg",
            Self::Wave(_) => "wav",
        }
    }

    fn reader(&self, at: u64) -> Box<dyn Read> {
        match self {
            Self::File(song) => Box::new(Reader::new(Arc::clone(song), at)),
            Self::Wave(wave) => Box::new(wave.reader(at)),
        }
    }
}

struct Entry {
    token: String,
    file: [u8; 20],
    samples: bool,
    body: Body,
}

/// The songs opened last, the newest at the end.
type Songs = Arc<Mutex<Vec<Entry>>>;

fn lock(songs: &Songs) -> MutexGuard<'_, Vec<Entry>> {
    songs.lock().unwrap_or_else(PoisonError::into_inner)
}

pub(crate) struct Server {
    songs: Songs,
    address: SocketAddr,
}

impl Server {
    pub(crate) fn start() -> io::Result<Self> {
        let songs = Songs::default();
        let listener = TcpListener::bind((Ipv4Addr::LOCALHOST, 0))?;
        let address = listener.local_addr()?;
        listen(listener, Arc::clone(&songs))?;
        Ok(Self { songs, address })
    }

    /// Listens again where the system closed the door, as iOS does to an app
    /// it suspends. The port stays, as open songs are known by it.
    fn keep_open(&self) -> io::Result<()> {
        if TcpStream::connect_timeout(&self.address, Duration::from_secs(1)).is_ok() {
            return Ok(());
        }
        listen(TcpListener::bind(self.address)?, Arc::clone(&self.songs))
    }

    fn open_song(&self, entry: &Entry) -> OpenSong {
        let container = entry.body.container();
        OpenSong {
            url: format!("http://{}/{}/song.{container}", self.address, entry.token),
            container,
            bytes: entry.body.len(),
        }
    }

    /// The song of `request` when it is still open, which reads on from the
    /// addresses the request has.
    pub(crate) fn reopen(&self, request: &SongRequest) -> Result<Option<OpenSong>, Failure> {
        let mut songs = lock(&self.songs);
        let Some(index) = songs
            .iter()
            .position(|song| song.file == request.file && song.samples == request.samples)
        else {
            return Ok(None);
        };
        self.keep_open()?;
        let entry = songs.remove(index);
        entry.body.song().move_to(request.addresses.clone());
        let open = self.open_song(&entry);
        songs.push(entry);
        Ok(Some(open))
    }

    pub(crate) fn add(&self, request: &SongRequest, body: Body) -> Result<OpenSong, Failure> {
        self.keep_open()?;
        let mut token = [0; 16];
        getrandom::fill(&mut token).map_err(io::Error::other)?;
        let entry = Entry {
            token: token.iter().map(|byte| format!("{byte:02x}")).collect(),
            file: request.file,
            samples: request.samples,
            body,
        };
        let open = self.open_song(&entry);
        let mut songs = lock(&self.songs);
        songs.push(entry);
        if songs.len() > KEPT {
            songs.remove(0);
        }
        Ok(open)
    }

    pub(crate) fn clear(&self) {
        lock(&self.songs).clear();
    }
}

fn listen(listener: TcpListener, songs: Songs) -> io::Result<()> {
    std::thread::Builder::new()
        .name("spotify-songs".into())
        .spawn(move || {
            while let Ok((stream, _)) = listener.accept() {
                let songs = Arc::clone(&songs);
                let _ = std::thread::Builder::new()
                    .name("spotify-song".into())
                    .spawn(move || {
                        let _ = answer(stream, &songs);
                    });
            }
        })?;
    Ok(())
}

fn read_head(stream: &mut TcpStream) -> io::Result<String> {
    stream.set_read_timeout(Some(Duration::from_secs(10)))?;
    let mut head = Vec::new();
    let mut buffer = [0; 1024];
    while !head.windows(4).any(|end| end == b"\r\n\r\n") {
        let count = stream.read(&mut buffer)?;
        if count == 0 || head.len() + count > LONGEST_HEAD {
            return Err(io::ErrorKind::InvalidData.into());
        }
        head.extend_from_slice(&buffer[..count]);
    }
    String::from_utf8(head).map_err(|_| io::ErrorKind::InvalidData.into())
}

/// The first and last byte asked for of `size`; None for a range that is not
/// in the file. The flag tells whether a part was asked for at all.
fn range_in(head: &str, size: u64) -> Option<(u64, u64, bool)> {
    let last = size.checked_sub(1)?;
    let range = head.lines().skip(1).find_map(|line| {
        let (name, value) = line.split_once(':')?;
        name.eq_ignore_ascii_case("range")
            .then(|| value.trim().strip_prefix("bytes="))?
    });
    let Some((from, to)) = range.and_then(|range| range.split_once('-')) else {
        return Some((0, last, false));
    };
    let (from, to) = (from.trim().parse().ok(), to.trim().parse::<u64>().ok());
    match (from, to) {
        (Some(from), _) if from > last => None,
        (Some(from), to) => Some((from, to.unwrap_or(last).min(last), true)),
        (None, Some(0)) => None,
        (None, Some(end)) => Some((size.saturating_sub(end), last, true)),
        (None, None) => Some((0, last, false)),
    }
}

fn refuse(stream: &mut TcpStream, status: &str, more: &str) -> io::Result<()> {
    write!(
        stream,
        "HTTP/1.1 {status}\r\nContent-Length: 0\r\n{more}Connection: close\r\n\r\n"
    )
}

fn answer(mut stream: TcpStream, songs: &Songs) -> io::Result<()> {
    let head = read_head(&mut stream)?;
    let mut line = head.lines().next().unwrap_or_default().split(' ');
    let (method, path) = (line.next(), line.next().unwrap_or_default());
    let token = path.split('/').nth(1).unwrap_or_default();
    let body = lock(songs)
        .iter()
        .find(|song| song.token == token)
        .map(|song| song.body.clone());
    let Some(body) = body else {
        return refuse(&mut stream, "404 Not Found", "");
    };
    let size = body.len();
    let Some((from, to, part)) = range_in(&head, size) else {
        let more = format!("Content-Range: bytes */{size}\r\n");
        return refuse(&mut stream, "416 Range Not Satisfiable", &more);
    };
    let length = to + 1 - from;
    let mut reader = body.reader(from).take(length);
    let mut buffer = vec![0; 32 << 10];
    // What fails at once is told with a status, so that the app looks for
    // the song again.
    let mut count = 0;
    if method != Some("HEAD") {
        count = match reader.read(&mut buffer) {
            Ok(count) => count,
            Err(error) if error.kind() == io::ErrorKind::PermissionDenied => {
                return refuse(&mut stream, "403 Forbidden", "");
            }
            Err(_) => return refuse(&mut stream, "502 Bad Gateway", ""),
        };
    }
    let status = if part {
        "206 Partial Content"
    } else {
        "200 OK"
    };
    let range = if part {
        format!("Content-Range: bytes {from}-{to}/{size}\r\n")
    } else {
        String::new()
    };
    write!(
        stream,
        "HTTP/1.1 {status}\r\nContent-Type: audio/{}\r\nContent-Length: {length}\r\n\
         Accept-Ranges: bytes\r\n{range}Connection: close\r\n\r\n",
        body.container(),
    )?;
    while count > 0 {
        stream.write_all(&buffer[..count])?;
        count = reader.read(&mut buffer)?;
    }
    Ok(())
}
