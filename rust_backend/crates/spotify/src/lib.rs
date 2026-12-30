//! Songs of a Spotify account that pays for them, played as Spotify's own
//! apps play them.
//!
//! The app finds the song, its file and where that lies; this crate asks for
//! the key as the account, reads the file as it plays and serves it on this
//! device. The audio is opened in memory only: nothing is written to disk,
//! and no key leaves the crate.

mod link;
mod serve;
mod song;
mod speaker;
mod wave;
mod wire;

use std::io;
use std::sync::{Arc, Mutex, PoisonError};
use std::time::Duration;

use mornye_network::{HttpRequest, NetworkService, NetworkSession};

use link::Link;
use serve::{Body, Server};
use song::Song;
pub use speaker::SpeakerSignIn;
use wave::Wave;

/// Why a song does not play.
#[derive(Debug, thiserror::Error)]
pub enum Failure {
    #[error("sign in to Spotify again")]
    SignIn,
    #[error("Spotify plays songs in other apps only with Premium")]
    Premium,
    #[error("rate limit: Spotify asks to wait")]
    RateLimited,
    #[error("the song is not available to this account")]
    Refused,
    /// The address of the file no longer works.
    #[error("the address of the song has expired")]
    Expired,
    #[error("request cancelled")]
    Cancelled,
    #[error("Spotify does not answer: {0}")]
    Unavailable(String),
}

impl Failure {
    /// The name the app knows it by.
    pub fn code(&self) -> &'static str {
        match self {
            Self::SignIn => "sign_in",
            Self::Premium => "premium",
            Self::RateLimited => "rate_limited",
            Self::Refused => "refused",
            Self::Expired => "expired",
            Self::Cancelled => "cancelled",
            Self::Unavailable(_) => "unavailable",
        }
    }
}

impl From<io::Error> for Failure {
    fn from(error: io::Error) -> Self {
        Self::Unavailable(error.to_string())
    }
}

/// A song to play: the audio file `file` of `track`, which lies at each of
/// `addresses`.
#[derive(Clone, Debug)]
pub struct SongRequest {
    /// Signs in as the account.
    pub access: String,
    /// What this installation is called at Spotify.
    pub device: String,
    pub track: [u8; 16],
    pub file: [u8; 20],
    pub addresses: Vec<String>,
    /// Serves samples in a WAV file, for a player without Ogg Vorbis.
    pub samples: bool,
}

/// Where a song plays from on this device.
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct OpenSong {
    pub url: String,
    pub container: &'static str,
    pub bytes: u64,
}

const POINTS: &str = "https://apresolve.spotify.com/?type=accesspoint";
const FALLBACK_POINT: &str = "ap.spotify.com:443";

pub struct Spotify {
    session: Arc<NetworkSession>,
    server: Server,
    link: Mutex<Option<(String, Arc<Link>)>>,
    points: Mutex<Vec<String>>,
}

impl Spotify {
    pub fn new(network: &Arc<NetworkService>) -> io::Result<Self> {
        Ok(Self {
            session: network.native_session(Duration::from_secs(15)),
            server: Server::start()?,
            link: Mutex::default(),
            points: Mutex::default(),
        })
    }

    /// Opens a song and returns where it plays from. One opened again keeps
    /// what was read of it, at its new `addresses`.
    pub fn open(
        &self,
        request: &SongRequest,
        check: &dyn Fn() -> Result<(), String>,
    ) -> Result<OpenSong, Failure> {
        check().map_err(|_| Failure::Cancelled)?;
        if let Some(open) = self.server.reopen(request)? {
            return Ok(open);
        }
        let key = self.key(request, check)?;
        let song = Arc::new(Song::open(
            Arc::clone(&self.session),
            request.addresses.clone(),
            key,
            check,
        )?);
        let body = if request.samples {
            Body::Wave(Arc::new(Wave::open(song)?))
        } else {
            Body::File(song)
        };
        self.server.add(request, body)
    }

    fn key(
        &self,
        request: &SongRequest,
        check: &dyn Fn() -> Result<(), String>,
    ) -> Result<link::Key, Failure> {
        let mut held = self.link.lock().unwrap_or_else(PoisonError::into_inner);
        if let Some((device, link)) = &*held
            && *device == request.device
            && link.is_open()
        {
            let link = Arc::clone(link);
            match link.key(&request.track, &request.file, check) {
                // The line can have died unnoticed.
                Err(Failure::Unavailable(_)) => {}
                done => return done,
            }
        }
        let link = self.sign_in(&mut held, &request.access, &request.device, check)?;
        link.key(&request.track, &request.file, check)
    }

    /// A new connection as the account, in place of the one `held`.
    fn sign_in(
        &self,
        held: &mut Option<(String, Arc<Link>)>,
        access: &str,
        device: &str,
        check: &dyn Fn() -> Result<(), String>,
    ) -> Result<Arc<Link>, Failure> {
        *held = None;
        let link = Arc::new(Link::open(&self.points(check), access, device)?);
        *held = Some((device.into(), Arc::clone(&link)));
        Ok(link)
    }

    /// What signs a speaker on the local network in to the account `user`,
    /// which only the speaker with this id and public key can open.
    pub fn speaker_sign_in(
        &self,
        access: &str,
        device: &str,
        user: &str,
        speaker: &str,
        speaker_key: &str,
        check: &dyn Fn() -> Result<(), String>,
    ) -> Result<SpeakerSignIn, Failure> {
        let mut held = self.link.lock().unwrap_or_else(PoisonError::into_inner);
        let link = match &*held {
            Some((name, link)) if name == device && link.is_open() => Arc::clone(link),
            _ => self.sign_in(&mut held, access, device, check)?,
        };
        let stored = link.stored.as_ref().ok_or(Failure::Refused)?;
        speaker::seal(stored, user, speaker, speaker_key)
    }

    /// The access points nearby, asked for once.
    fn points(&self, check: &dyn Fn() -> Result<(), String>) -> Vec<String> {
        let mut points = self.points.lock().unwrap_or_else(PoisonError::into_inner);
        if points.is_empty() {
            *points = self.nearby(check).unwrap_or_default();
        }
        // Some networks let only the port of web pages through.
        let mut all: Vec<String> = points.iter().take(2).cloned().collect();
        all.extend(points.iter().find(|point| point.ends_with(":443")).cloned());
        all.push(FALLBACK_POINT.into());
        all.dedup();
        all
    }

    fn nearby(&self, check: &dyn Fn() -> Result<(), String>) -> Option<Vec<String>> {
        let request = get(POINTS, None);
        let response = self.session.request(request, check).ok()?;
        let json: serde_json::Value = serde_json::from_slice(&response.body).ok()?;
        let points = json.get("accesspoint")?.as_array()?;
        Some(
            points
                .iter()
                .filter_map(|point| point.as_str().map(str::to_owned))
                .collect(),
        )
    }

    /// Forgets the account, as after it was signed out.
    pub fn sign_out(&self) {
        *self.link.lock().unwrap_or_else(PoisonError::into_inner) = None;
        self.server.clear();
    }
}

pub(crate) fn get(url: &str, range: Option<(u64, u64)>) -> HttpRequest {
    HttpRequest {
        url: url.into(),
        method: "GET".into(),
        body: String::new(),
        headers: range
            .map(|(from, to)| ("Range".into(), format!("bytes={from}-{to}")))
            .into_iter()
            .collect(),
        default_json: false,
        user_agent: "Mozilla/5.0".into(),
    }
}

#[cfg(test)]
mod tests;
