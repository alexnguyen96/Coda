//! AirPlay 1, which AirPort Express, Sonos and most hi-fi brands take. The
//! receiver fetches nothing by itself: the app decodes the song, and this
//! device sends the audio as it is to be heard, by a clock the two share.

use crate::discovery::{Device, Kind};
use crate::sender::{self, Emit};
use crate::session::{Commands, Control, Item, LOAD_BUDGET, Remote, Reply};
use crate::status::{self, Status, state};
use crate::{http, mdns};
use bytes::Bytes;
use mdns_sd::ResolvedService;
use serde_json::json;
use std::net::{Ipv4Addr, SocketAddr};
use std::sync::{Arc, Mutex};
use std::time::Duration;
use tokio::io::AsyncReadExt;
use tokio::net::{TcpListener, UdpSocket};
use tokio::sync::mpsc;
use tokio::task::JoinHandle;
use tokio::time::{self, Instant, MissedTickBehavior};
use url::Url;

pub(crate) mod alac;
mod rtsp;
mod stream;

use rtsp::{Failure, Rtsp};
use stream::{Event, Ports, Stream};

/// How long the app may take to open a song and begin to send it.
const FEED_LIMIT: Duration = Duration::from_secs(20);
/// What a load may take, below what its caller waits.
const LOAD_LIMIT: Duration = LOAD_BUDGET.saturating_sub(Duration::from_secs(5));
/// How often a receiver is asked whether it is still there.
const ALIVE: Duration = Duration::from_secs(10);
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

/// An instance is called `<hardware address>@<name>`.
pub(crate) fn device(service: &ResolvedService) -> Option<Device> {
    let instance = mdns_sd::instance_name_unescaped(&service.fullname);
    let (address, name) = instance.split_once('@')?;
    let name = name.trim();
    if address.is_empty() || name.is_empty() || service.port == 0 {
        return None;
    }
    let mut device = Device::new(
        Kind::Airplay,
        &format!("airplay:{address}"),
        name,
        &mdns::txt(service, "am"),
        mdns::ipv4(service)?,
        service.port,
    );
    device.signs = mdns::txt(service, "et").split(',').any(|kind| kind == "4");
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
    value
        .is_finite()
        .then(|| (value / RANGE + 1.0).clamp(0.0, 1.0))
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

pub(crate) async fn connect(
    device: Device,
    status: Arc<Mutex<Status>>,
    emit: Emit,
) -> Result<Remote, String> {
    let mut random = [0; 36];
    getrandom::fill(&mut random).map_err(|error| error.to_string())?;
    let (key, id) = random.split_at(32);
    let id = u32::from_be_bytes(id.try_into().expect("four bytes"));
    let address = SocketAddr::new(device.host, device.port);
    let mut rtsp = Rtsp::connect(address, id).await?;
    match rtsp.request("OPTIONS", "*", &[], &[]).await {
        // Whether there is more to do shows with the next request.
        Ok(_) | Err(Failure::Refused(_)) => {}
        Err(failure) => return Err(failure.into()),
    }
    if device.signs {
        // The receiver signs our key, which is of interest to no one here.
        // It takes no session before that.
        let body = [&[1], key].concat();
        let headers = [("Content-Type", "application/octet-stream")];
        rtsp.request("POST", "/auth-setup", &headers, &body).await?;
    }

    let local = rtsp.local()?;
    let host = device.host;
    let session = format!(
        "v=0\r\no=iTunes {id} 0 IN IP4 {local}\r\ns=iTunes\r\nc=IN IP4 {host}\r\nt=0 0\r\n\
         m=audio 0 RTP/AVP 96\r\na=rtpmap:96 AppleLossless\r\n\
         a=fmtp:96 {} 0 16 40 10 14 2 255 0 0 44100\r\n",
        alac::FRAMES
    );
    let headers = [("Content-Type", "application/sdp")];
    rtsp.ask("ANNOUNCE", &headers, session.as_bytes()).await?;

    let socket = async || {
        UdpSocket::bind((local, 0))
            .await
            .map_err(|error| format!("Could not open a port for AirPlay: {error}"))
    };
    let (audio, control, timing) = (socket().await?, socket().await?, socket().await?);
    let port = |socket: &UdpSocket| socket.local_addr().map(|a| a.port()).unwrap_or_default();
    let transport = format!(
        "RTP/AVP/UDP;unicast;interleaved=0-1;mode=record;control_port={};timing_port={}",
        port(&control),
        port(&timing),
    );
    // The receiver asks for the time as soon as it knows where.
    let clock = Task::spawn(stream::keep_time(timing, host));
    let answer = rtsp.ask("SETUP", &[("Transport", &transport)], &[]).await?;
    rtsp.join(&answer);
    let agreed = answer.header("Transport").unwrap_or_default();
    let (Some(to), Some(control_to)) = (
        rtsp::port(agreed, "server_port"),
        rtsp::port(agreed, "control_port"),
    ) else {
        return Err("The AirPlay device gave no address for the audio".into());
    };

    let (teller, events) = mpsc::unbounded_channel();
    let stream = Stream::new(teller)?;
    let headers = [("Range", "npt=0-"), ("RTP-Info", &place(stream.mark()))];
    rtsp.ask("RECORD", &headers, &[]).await?;
    let ports = Ports {
        audio: SocketAddr::new(host, to),
        control: SocketAddr::new(host, control_to),
    };
    let sending = Task::spawn(stream::send(Arc::clone(&stream), audio, control, ports));

    let volume = match parameters(&mut rtsp, "GET_PARAMETER", "volume\r\n").await {
        Ok(answer) => level(&answer.body),
        Err(_) => None,
    };
    let volume = match volume {
        Some(volume) => Some(volume),
        // Some take a volume without telling theirs.
        None => set_volume(&mut rtsp, QUIET).await.ok().map(|()| QUIET),
    };
    if rtsp.is_lost() {
        return Err(GONE.into());
    }

    let (painter, pictures) = mpsc::unbounded_channel();
    let player = Player {
        rtsp,
        stream,
        status,
        emit,
        song: None,
        loading: None,
        sounding: false,
        feed: None,
        painter,
        painting: None,
        _tasks: [clock, sending],
    };
    player.update(|status| status.start(device, volume));
    let (remote, commands) = Remote::channel();
    tokio::spawn(player.run(commands, events, pictures));
    Ok(remote)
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
    _tasks: [Task; 2],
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
        let mut alive = time::interval_at(Instant::now() + ALIVE, ALIVE);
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
                    let _ = self.rtsp.request("OPTIONS", "*", &[], &[]).await;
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
