//! AirPlay, in its first version, which AirPort Express, Sonos and most
//! hi-fi brands take, and in the second, which HomePods, Apple TVs and TVs
//! ask for. The receiver fetches nothing by itself: the app decodes the
//! song, and this device sends the audio as it is to be heard, by a clock
//! the two share.

use crate::discovery::{Airplay, Device, Kind};
use crate::sender::{self, Emit};
use crate::session::{Commands, Control, Item, LOAD_BUDGET, Remote, Reply};
use crate::status::{self, Status, state};
use crate::{http, mdns};
use bytes::Bytes;
use mdns_sd::ResolvedService;
use serde_json::json;
use std::net::{IpAddr, Ipv4Addr};
use std::sync::{Arc, Mutex};
use std::time::Duration;
use tokio::io::AsyncReadExt;
use tokio::net::{TcpListener, UdpSocket};
use tokio::sync::mpsc;
use tokio::task::JoinHandle;
use tokio::time::{self, Instant, MissedTickBehavior};
use url::Url;

pub(crate) mod alac;
mod classic;
mod modern;
mod pairing;
mod plist;
mod rtsp;
mod sealed;
mod stream;
#[cfg(test)]
mod tests;

use rtsp::{Failure, Rtsp};
use stream::{Event, Stream};

/// How long the app may take to open a song and begin to send it.
const FEED_LIMIT: Duration = Duration::from_secs(20);
/// What a load may take, below what its caller waits.
const LOAD_LIMIT: Duration = LOAD_BUDGET.saturating_sub(Duration::from_secs(5));
/// How often a receiver is asked whether it is still there.
const ALIVE: Duration = Duration::from_secs(10);
const FEEDBACK: Duration = Duration::from_secs(2);
const PROGRESS: Duration = Duration::from_millis(500);
const PICTURE_LIMIT: usize = 2 << 20;
const PICTURE_TIMEOUT: Duration = Duration::from_secs(20);
/// Where the slider starts on a receiver that does not tell its volume.
const QUIET: f64 = 0.4;
/// The range of the slider in decibels, and what stands for silence.
const RANGE: f64 = 30.0;
const MUTE: f64 = -144.0;

const NOTHING: &str = "No audio is loaded";
const UNREADABLE: &str = "The song could not be decoded for AirPlay";
const GONE: &str = "The AirPlay device did not respond";
const NOWHERE: &str = "The AirPlay device gave no address for the audio";

/// Two hexadecimal numbers in one, such as `0x4A7FDFD5,0xBC157FDE`, of which
/// the first is the lower half.
fn bits(text: &str) -> u64 {
    let part = |text: &str| {
        let digits = text.trim().trim_start_matches("0x");
        u64::from_str_radix(digits, 16).unwrap_or_default()
    };
    match text.split_once(',') {
        Some((low, high)) => part(high) << 32 | part(low) & 0xffff_ffff,
        None => part(text),
    }
}

/// A receiver announces itself for each version. In the first an instance is
/// called `<hardware address>@<name>`, in the second just by its name.
pub(crate) fn device(service: &ResolvedService) -> Option<Device> {
    let instance = mdns_sd::instance_name_unescaped(&service.fullname);
    let text = |key: &str| mdns::txt(service, key);
    let either = |first: &str, second: &str| {
        let value = text(first);
        if value.is_empty() {
            text(second)
        } else {
            value
        }
    };
    let second = service.ty_domain.starts_with("_airplay.");
    let (address, name) = if second {
        (text("deviceid").replace(':', ""), &*instance)
    } else {
        let (address, name) = instance.split_once('@')?;
        (address.to_owned(), name)
    };
    let (address, name) = (address.to_ascii_uppercase(), name.trim());
    if address.is_empty() || name.is_empty() || service.port == 0 {
        return None;
    }
    let model = either("am", "model");
    let features = bits(&either("ft", "features"));
    let state = bits(&either("sf", "flags"));
    // Media control and pairing of the second version.
    let modern = features & (1 << 38 | 1 << 48) != 0;
    let speaker = model.starts_with("AudioAccessory");
    let classic = !second && !(modern && (speaker || model.starts_with("AppleTV")));
    let airplay = Airplay {
        signs: classic && text("et").split(',').any(|kind| kind == "4"),
        classic,
        modern,
        // A HomePod has nothing to show a code on.
        coded: state & 0x208 != 0 && !speaker,
        locked: state & 0x80 != 0 || text("pw") == "true",
    };
    // What takes only pictures is of no use.
    if second && (!modern || features & 1 << 9 == 0) {
        return None;
    }
    let mut device = Device::new(
        Kind::Airplay,
        &format!("airplay:{address}"),
        name,
        &model,
        mdns::ipv4(service)?,
        service.port,
    );
    device.airplay = airplay;
    Some(device)
}

fn decibels(level: f64) -> f64 {
    if level <= 0.0 {
        MUTE
    } else {
        (level.min(1.0) - 1.0) * RANGE
    }
}

/// The level in the answer to a question for the volume.
fn level(answer: &[u8]) -> Option<f64> {
    let text = std::str::from_utf8(answer).ok()?;
    let (_, value) = text
        .lines()
        .filter_map(|line| line.split_once(':'))
        .find(|(name, _)| name.trim() == "volume")?;
    let value: f64 = value.trim().parse().ok()?;
    value.is_finite().then(|| slider(value))
}

fn slider(decibels: f64) -> f64 {
    (decibels / RANGE + 1.0).clamp(0.0, 1.0)
}

/// Ends its task when dropped.
struct Task(JoinHandle<()>);

impl Task {
    fn spawn(work: impl Future<Output = ()> + Send + 'static) -> Self {
        Self(tokio::spawn(work))
    }
}

impl Drop for Task {
    fn drop(&mut self) {
        self.0.abort();
    }
}

async fn set_volume(rtsp: &mut Rtsp, level: f64) -> Result<(), Failure> {
    let body = format!("volume: {:.6}\r\n", decibels(level));
    parameters(rtsp, "SET_PARAMETER", &body).await.map(drop)
}

async fn parameters(rtsp: &mut Rtsp, method: &str, body: &str) -> Result<rtsp::Answer, Failure> {
    let headers = [("Content-Type", "text/parameters")];
    rtsp.ask(method, &headers, body.as_bytes()).await
}

fn place((sequence, time): (u16, u32)) -> String {
    format!("seq={sequence};rtptime={time}")
}

/// What the app has to open a receiver that lets not everybody in.
#[derive(Clone, Default)]
pub(crate) struct Access {
    /// The code the receiver shows.
    pub(crate) code: Option<String>,
    pub(crate) password: Option<String>,
    /// What an earlier `connect` returned for it.
    pub(crate) pairing: Option<String>,
    pub(crate) door: Door,
}

/// The connection to the receiver that is showing a code, with its id.
#[derive(Clone, Default)]
pub(crate) struct Door(Arc<tokio::sync::Mutex<Option<(String, Rtsp)>>>);

/// How a receiver is kept from giving up on this app.
#[derive(Clone, Copy)]
enum Alive {
    Options,
    Feedback,
}

/// A session that is set up and waits for a song.
struct Opened {
    rtsp: Rtsp,
    stream: Arc<Stream>,
    events: mpsc::UnboundedReceiver<(u64, Event)>,
    volume: Option<f64>,
    alive: Alive,
    tasks: Vec<Task>,
    pairing: Option<String>,
}

struct Sockets {
    audio: UdpSocket,
    control: UdpSocket,
    timing: UdpSocket,
    control_port: u16,
    timing_port: u16,
}

async fn sockets(local: IpAddr) -> Result<Sockets, String> {
    let socket = async || {
        let socket = UdpSocket::bind((local, 0)).await?;
        let port = socket.local_addr()?.port();
        Ok((socket, port))
    };
    let failed = |error: std::io::Error| format!("Could not open a port for AirPlay: {error}");
    let ((audio, _), (control, control_port), (timing, timing_port)) = (
        socket().await.map_err(failed)?,
        socket().await.map_err(failed)?,
        socket().await.map_err(failed)?,
    );
    Ok(Sockets {
        audio,
        control,
        timing,
        control_port,
        timing_port,
    })
}

/// Speakers of other makers take either version, and the older one asks for
/// less. Who refuses that gets the newer one, and Apple's own only that.
async fn open(device: &Device, access: &Access) -> Result<Opened, String> {
    let traits = device.airplay;
    let known = access.code.is_some() || access.pairing.is_some();
    if traits.modern && (known || !traits.classic) {
        return Ok(modern::open(device, access).await?);
    }
    let failure = match classic::open(device, access).await {
        Ok(opened) => return Ok(opened),
        Err(failure) => failure,
    };
    if !traits.modern || matches!(failure, Failure::Refused(401 | 453)) {
        return Err(failure.into());
    }
    modern::open(device, access).await.map_err(String::from)
}

/// Returns the session, and the pairing where a new one was made.
pub(crate) async fn connect(
    device: Device,
    access: Access,
    status: Arc<Mutex<Status>>,
    emit: Emit,
) -> Result<(Remote, Option<String>), String> {
    let mut opened = open(&device, &access).await?;
    let volume = match opened.volume {
        Some(volume) => Some(volume),
        // Some take a volume without telling theirs.
        None => set_volume(&mut opened.rtsp, QUIET)
            .await
            .ok()
            .map(|()| QUIET),
    };
    if opened.rtsp.is_lost() {
        return Err(GONE.into());
    }

    let (painter, pictures) = mpsc::unbounded_channel();
    let player = Player {
        rtsp: opened.rtsp,
        stream: opened.stream,
        status,
        emit,
        song: None,
        loading: None,
        sounding: false,
        feed: None,
        painter,
        painting: None,
        alive: opened.alive,
        _tasks: opened.tasks,
    };
    player.update(|status| status.start(device, volume));
    let (remote, commands) = Remote::channel();
    tokio::spawn(player.run(commands, opened.events, pictures));
    Ok((remote, opened.pairing))
}

struct Song {
    item: Item,
    /// Where in the song, in seconds, the audio being fed begins.
    from: f64,
    turn: u64,
    /// There is enough of it to play.
    ready: bool,
    /// It is to be heard as soon as it is ready.
    wanted: bool,
    picture: Option<Bytes>,
    /// The receiver has its title and picture.
    told: bool,
}

struct Player {
    rtsp: Rtsp,
    stream: Arc<Stream>,
    status: Arc<Mutex<Status>>,
    emit: Emit,
    song: Option<Song>,
    /// Who waits for the song to be ready, and until when.
    loading: Option<(Reply, Instant)>,
    /// The receiver has audio that a flush would take back.
    sounding: bool,
    feed: Option<Task>,
    painter: mpsc::UnboundedSender<(i64, Bytes)>,
    painting: Option<Task>,
    alive: Alive,
    _tasks: Vec<Task>,
}

impl Player {
    fn update(&self, change: impl FnOnce(&mut Status)) {
        let snapshot = {
            let mut status = self.status.lock().expect("cast status");
            change(&mut status);
            status.snapshot()
        };
        (self.emit)("castStatus", snapshot);
    }

    async fn run(
        mut self,
        mut commands: Commands,
        mut events: mpsc::UnboundedReceiver<(u64, Event)>,
        mut pictures: mpsc::UnboundedReceiver<(i64, Bytes)>,
    ) {
        let mut progress = time::interval(PROGRESS);
        progress.set_missed_tick_behavior(MissedTickBehavior::Skip);
        let pause = match self.alive {
            Alive::Options => ALIVE,
            Alive::Feedback => FEEDBACK,
        };
        let mut alive = time::interval_at(Instant::now() + pause, pause);
        alive.set_missed_tick_behavior(MissedTickBehavior::Skip);
        loop {
            let until = self.loading.as_ref().map(|(_, until)| *until);
            tokio::select! {
                command = commands.recv() => {
                    let (control, reply) = match command {
                        Some((control, reply)) => (control, Some(reply)),
                        None => (Control::Disconnect, None),
                    };
                    if matches!(control, Control::Disconnect) {
                        self.stream.reset();
                        let _ = self.rtsp.ask("TEARDOWN", &[], &[]).await;
                        self.update(|status| status.connected = false);
                        if let Some(reply) = reply {
                            let _ = reply.send(Ok(()));
                        }
                        return;
                    }
                    let Some(reply) = reply.filter(|reply| !reply.is_closed()) else {
                        continue;
                    };
                    if let Control::Load(item) = control {
                        self.load(*item, reply).await;
                    } else {
                        let _ = reply.send(self.command(control).await);
                    }
                }
                Some((turn, event)) = events.recv() => self.hear(turn, event).await,
                Some((token, picture)) = pictures.recv() => self.paint(token, picture).await,
                _ = progress.tick() => {
                    let playing = self.status.lock().expect("cast status").player_state
                        == state::PLAYING;
                    if playing {
                        let position = self.position();
                        self.update(|status| status.report(position));
                    }
                }
                _ = alive.tick() => {
                    let (method, of) = match self.alive {
                        Alive::Options => ("OPTIONS", "*"),
                        Alive::Feedback => ("POST", "/feedback"),
                    };
                    let _ = self.rtsp.request(method, of, &[], &[]).await;
                }
                () = time::sleep_until(until.unwrap_or_else(Instant::now)), if until.is_some() => {
                    self.refuse(UNREADABLE);
                }
            }
            if self.rtsp.is_lost() {
                self.stream.reset();
                self.update(|status| status.end(GONE));
                return;
            }
        }
    }

    fn position(&self) -> f64 {
        let from = self.song.as_ref().map_or(0.0, |song| song.from);
        from + self.stream.position()
    }

    /// The load being waited for has come to nothing.
    fn refuse(&mut self, reason: &str) {
        if let Some((reply, _)) = self.loading.take() {
            self.feed = None;
            self.song = None;
            self.stream.reset();
            let _ = reply.send(Err(reason.into()));
        }
    }

    async fn load(&mut self, item: Item, reply: Reply) {
        self.refuse("Another song was chosen");
        self.stream.reset();
        if let Err(reason) = self.flush().await {
            let _ = reply.send(Err(reason));
            return;
        }
        self.painting = item.artwork.as_deref().and_then(|url| {
            let (url, token) = (Url::parse(url).ok()?, item.token);
            let painter = self.painter.clone();
            Some(Task::spawn(async move {
                let picture = http::fetch(&url, PICTURE_LIMIT, PICTURE_TIMEOUT).await;
                if let Ok(picture) = picture {
                    let _ = painter.send((token, picture));
                }
            }))
        });
        self.song = Some(Song {
            item,
            from: 0.0,
            turn: 0,
            ready: false,
            wanted: false,
            picture: None,
            told: false,
        });
        match self.open(0.0).await {
            Ok(()) => self.loading = Some((reply, Instant::now() + LOAD_LIMIT)),
            Err(reason) => {
                self.song = None;
                let _ = reply.send(Err(reason));
            }
        }
    }

    /// Asks the app for the song from `from` seconds on.
    async fn open(&mut self, from: f64) -> Result<(), String> {
        self.feed = None;
        let song = self.song.as_mut().ok_or(NOTHING)?;
        let turn = self.stream.reset();
        (song.from, song.turn, song.ready) = (from, turn, false);
        let failed = |error: std::io::Error| format!("Could not read the song: {error}");
        let door = TcpListener::bind((Ipv4Addr::LOCALHOST, 0))
            .await
            .map_err(failed)?;
        let address = door.local_addr().map_err(failed)?;
        self.feed = Some(Task::spawn(read(door, Arc::clone(&self.stream), turn)));
        (self.emit)(
            "castFeed",
            json!({"castFeed": {
                "url": song.item.url,
                "position": (from * 1000.0) as i64,
                "address": format!("tcp://{address}"),
            }}),
        );
        Ok(())
    }

    /// Has the receiver drop what it has not played.
    async fn flush(&mut self) -> Result<(), String> {
        if !self.sounding {
            return Ok(());
        }
        self.sounding = false;
        let place = place(self.stream.mark());
        self.rtsp.ask("FLUSH", &[("RTP-Info", &place)], &[]).await?;
        Ok(())
    }

    async fn start(&mut self) {
        let first = self.stream.play();
        self.sounding = true;
        let position = self.position();
        self.update(|status| {
            status.idle_reason = None;
            status.player_state = state::PLAYING;
            status.report(position);
        });
        self.describe(first, position).await;
    }

    /// Tells what plays, for receivers with a display. Playing goes on
    /// without it.
    async fn describe(&mut self, first: u32, position: f64) {
        let time = format!("rtptime={first}");
        let duration = self.status.lock().expect("cast status").duration;
        if duration > 0.0 {
            let samples = |seconds: f64| (seconds * stream::RATE) as u32;
            let start = first.wrapping_sub(samples(position));
            let end = start.wrapping_add(samples(duration));
            let body = format!("progress: {start}/{first}/{end}\r\n");
            let _ = parameters(&mut self.rtsp, "SET_PARAMETER", &body).await;
        }
        let Some(song) = self.song.as_mut().filter(|song| !song.told) else {
            return;
        };
        song.told = true;
        let tags = rtsp::song_tags(&song.item.title, &song.item.artist, &song.item.album);
        let headers = [
            ("Content-Type", "application/x-dmap-tagged"),
            ("RTP-Info", &time),
        ];
        let _ = self.rtsp.ask("SET_PARAMETER", &headers, &tags).await;
        if let Some(picture) = song.picture.take() {
            show(&mut self.rtsp, &time, &picture).await;
        }
    }

    async fn paint(&mut self, token: i64, picture: Bytes) {
        let Some(song) = self.song.as_mut().filter(|song| song.item.token == token) else {
            return;
        };
        if song.told {
            let time = format!("rtptime={}", self.stream.mark().1);
            show(&mut self.rtsp, &time, &picture).await;
        } else {
            song.picture = Some(picture);
        }
    }

    async fn hear(&mut self, turn: u64, event: Event) {
        let Some(song) = self.song.as_mut().filter(|song| song.turn == turn) else {
            return;
        };
        match event {
            Event::Ready => {
                song.ready = true;
                if let Some((reply, _)) = self.loading.take() {
                    let (token, duration) = (song.item.token, song.item.duration_seconds());
                    self.update(|status| status.begin_item(token, duration));
                    let _ = reply.send(Ok(()));
                } else if song.wanted {
                    self.start().await;
                }
            }
            Event::Empty if self.loading.is_some() => self.refuse(UNREADABLE),
            Event::Empty => {
                // There is nothing after the end, which is no fault.
                let duration = song.item.duration_seconds();
                let ended = duration > 0.0 && song.from + 2.0 >= duration;
                self.finish(if ended {
                    status::FINISHED
                } else {
                    status::ERROR
                });
            }
            Event::Starved => {
                song.ready = false;
                sender::log(&self.emit, "warn", "The song came too slowly for AirPlay");
                let position = self.position();
                self.update(|status| {
                    status.report(position);
                    status.player_state = state::BUFFERING;
                });
                let _ = self.flush().await;
            }
            Event::Finished => {
                self.finish(status::FINISHED);
                let _ = self.flush().await;
            }
        }
    }

    fn finish(&mut self, reason: &str) {
        let position = self.position();
        if let Some(song) = &mut self.song {
            (song.ready, song.wanted) = (false, false);
        }
        self.update(|status| {
            status.report(if status.duration > 0.0 && reason == status::FINISHED {
                status.duration
            } else {
                position
            });
            status.player_state = state::IDLE;
            status.idle_reason = Some(reason.into());
        });
    }

    async fn command(&mut self, control: Control) -> Result<(), String> {
        match control {
            Control::Play => {
                let song = self.song.as_mut().ok_or(NOTHING)?;
                if song.wanted {
                    return Ok(());
                }
                song.wanted = true;
                if song.ready {
                    self.start().await;
                    return Ok(());
                }
                if self
                    .status
                    .lock()
                    .expect("cast status")
                    .idle_reason
                    .is_some()
                {
                    self.open(0.0).await?;
                    self.update(|status| status.report(0.0));
                }
                self.update(|status| {
                    status.idle_reason = None;
                    status.player_state = state::BUFFERING;
                });
            }
            Control::Pause => {
                let Some(song) = self.song.as_mut().filter(|song| song.wanted) else {
                    return Ok(());
                };
                song.wanted = false;
                self.stream.pause();
                let position = self.position();
                self.update(|status| {
                    status.report(position);
                    status.player_state = state::PAUSED;
                });
                self.flush().await?;
            }
            Control::Seek(seconds) => {
                let song = self.song.as_ref().ok_or(NOTHING)?;
                let (wanted, duration) = (song.wanted, song.item.duration_seconds());
                let mut target = seconds.max(0.0);
                if duration > 0.0 {
                    target = target.min(duration);
                }
                self.open(target).await?;
                self.update(|status| {
                    status.idle_reason = None;
                    status.report(target);
                    status.player_state = if wanted {
                        state::BUFFERING
                    } else {
                        state::PAUSED
                    };
                });
                self.flush().await?;
            }
            Control::Volume(value) => {
                let value = value.clamp(0.0, 1.0);
                set_volume(&mut self.rtsp, value).await?;
                self.update(|status| status.volume = Some(value));
            }
            Control::Stop => {
                self.refuse("The song was stopped");
                (self.feed, self.song, self.painting) = (None, None, None);
                self.stream.reset();
                self.update(|status| {
                    status.token = None;
                    status.player_state = state::IDLE;
                    status.idle_reason = None;
                    status.report(0.0);
                });
                self.flush().await?;
            }
            Control::Load(_) | Control::Disconnect => unreachable!("handled by the loop"),
        }
        Ok(())
    }
}

async fn show(rtsp: &mut Rtsp, time: &str, picture: &[u8]) {
    let kind = match picture {
        [0xff, 0xd8, ..] => "image/jpeg",
        [0x89, b'P', b'N', b'G', ..] => "image/png",
        _ => return,
    };
    let headers = [("Content-Type", kind), ("RTP-Info", time)];
    let _ = rtsp.ask("SET_PARAMETER", &headers, picture).await;
}

/// Takes the decoded song from the one who comes to `door` with it.
async fn read(door: TcpListener, stream: Arc<Stream>, turn: u64) {
    let accepted = time::timeout(FEED_LIMIT, door.accept()).await;
    drop(door);
    if let Ok(Ok((mut song, _))) = accepted {
        let mut pcm = [0; alac::PCM_BYTES];
        loop {
            let mut length = 0;
            while length < pcm.len() {
                match song.read(&mut pcm[length..]).await {
                    Ok(0) | Err(_) => break,
                    Ok(read) => length += read,
                }
            }
            if length > 0 && !stream.push(turn, alac::encode(&pcm[..length]).into()).await {
                return;
            }
            if length < pcm.len() {
                break;
            }
        }
    }
    stream.end(turn);
}
