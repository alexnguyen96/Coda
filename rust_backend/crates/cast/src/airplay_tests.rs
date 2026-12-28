//! An AirPlay 1 session against a small receiver that keeps what it is sent.

use crate::airplay::{Access, alac, connect, device};
use crate::discovery::{Device, Kind, Registry};
use crate::session::{Control, Item, Remote};
use crate::status::{Status, state};
use mdns_sd::ServiceInfo;
use serde_json::Value;
use std::sync::{Arc, Mutex};
use std::time::Duration;
use tokio::io::{AsyncBufReadExt, AsyncReadExt, AsyncWriteExt, BufStream};
use tokio::net::{TcpListener, TcpStream, UdpSocket};
use tokio::sync::mpsc;
use tokio::time;

#[derive(Debug, Clone, Default)]
struct Request {
    line: String,
    headers: String,
    body: Vec<u8>,
}

impl Request {
    fn text(&self) -> String {
        String::from_utf8_lossy(&self.body).into_owned()
    }
}

#[derive(Default)]
struct Heard {
    requests: Vec<Request>,
    /// Sequence number, marker and payload, in the order of arrival.
    audio: Vec<(u16, bool, Vec<u8>)>,
    clocks: usize,
}

struct Speaker {
    device: Device,
    heard: Arc<Mutex<Heard>>,
    control: Arc<UdpSocket>,
    timing: Arc<UdpSocket>,
}

impl Speaker {
    /// One that answers `refuse` with a status of its own.
    async fn new(refuse: Option<(&'static str, &'static str)>) -> Self {
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let address = listener.local_addr().unwrap();
        let socket = async || Arc::new(UdpSocket::bind("127.0.0.1:0").await.unwrap());
        let (audio, control, timing) = (socket().await, socket().await, socket().await);
        let heard: Arc<Mutex<Heard>> = Arc::default();
        let mut device = Device::new(
            Kind::Airplay,
            "airplay:A1",
            "Den",
            "",
            address.ip(),
            address.port(),
        );
        device.airplay.signs = true;
        device.airplay.classic = true;

        let (kept, socket) = (Arc::clone(&heard), Arc::clone(&audio));
        tokio::spawn(async move {
            let mut packet = [0; 2048];
            while let Ok(length) = socket.recv(&mut packet).await {
                let sequence = u16::from_be_bytes([packet[2], packet[3]]);
                kept.lock().unwrap().audio.push((
                    sequence,
                    packet[1] == 0xe0,
                    packet[12..length].to_vec(),
                ));
            }
        });
        let ports = [&audio, &control, &timing].map(|s| s.local_addr().unwrap().port());
        let kept = Arc::clone(&heard);
        tokio::spawn(async move {
            let (stream, _) = listener.accept().await.unwrap();
            serve(BufStream::new(stream), kept, ports, refuse).await;
        });
        let speaker = Self {
            device,
            heard,
            control,
            timing,
        };
        speaker.count_clocks();
        speaker
    }

    fn count_clocks(&self) {
        let (kept, socket) = (Arc::clone(&self.heard), Arc::clone(&self.control));
        tokio::spawn(async move {
            let mut packet = [0; 2048];
            while let Ok(length) = socket.recv(&mut packet).await {
                match (packet[1], length) {
                    (0xd4, 20) => kept.lock().unwrap().clocks += 1,
                    // A packet that was asked for again.
                    (0xd6, _) => kept.lock().unwrap().audio.push((
                        u16::from_be_bytes([packet[6], packet[7]]),
                        false,
                        packet[16..length].to_vec(),
                    )),
                    _ => {}
                }
            }
        });
    }

    fn requests(&self, method: &str) -> Vec<Request> {
        let heard = self.heard.lock().unwrap();
        let wanted = |request: &&Request| request.line.starts_with(method);
        heard.requests.iter().filter(wanted).cloned().collect()
    }

    /// Where this device listens, from what it asked for.
    fn port(&self, name: &str) -> u16 {
        let setup = self.requests("SETUP").remove(0);
        let (_, rest) = setup.headers.split_once(&format!("{name}=")).unwrap();
        let digits = rest.find(|c: char| !c.is_ascii_digit()).unwrap();
        rest[..digits].parse().unwrap()
    }
}

async fn serve(
    mut stream: BufStream<TcpStream>,
    heard: Arc<Mutex<Heard>>,
    [audio, control, timing]: [u16; 3],
    refuse: Option<(&str, &str)>,
) {
    loop {
        let mut request = Request::default();
        if stream.read_line(&mut request.line).await.unwrap_or(0) == 0 {
            return;
        }
        while !request.headers.ends_with("\r\n\r\n") {
            stream.read_line(&mut request.headers).await.unwrap();
        }
        let header = |name: &str| {
            request.headers.lines().find_map(|line| {
                let (key, value) = line.split_once(": ")?;
                (key == name).then(|| value.to_owned())
            })
        };
        let length = header("Content-Length").map_or(0, |length| length.parse().unwrap());
        let sequence = header("CSeq").unwrap();
        request.body = vec![0; length];
        stream.read_exact(&mut request.body).await.unwrap();
        let line = request.line.clone();
        heard.lock().unwrap().requests.push(request);
        let mut status = "200 OK";
        let mut extra = String::new();
        let mut body = "";
        if let Some((method, code)) = refuse
            && line.starts_with(method)
        {
            status = code;
        } else if line.starts_with("SETUP") {
            extra = format!(
                "Session: 7;timeout=60\r\nTransport: RTP/AVP/UDP;unicast;mode=record;\
                 server_port={audio};control_port={control};timing_port={timing}\r\n"
            );
        } else if line.starts_with("GET_PARAMETER") {
            body = "volume: -15.000000\r\n";
        }
        let answer = format!(
            "RTSP/1.0 {status}\r\nCSeq: {sequence}\r\n{extra}Content-Length: {}\r\n\r\n{body}",
            body.len()
        );
        stream.write_all(answer.as_bytes()).await.unwrap();
        stream.flush().await.unwrap();
    }
}

pub(crate) struct App {
    pub(crate) remote: Remote,
    pub(crate) pairing: Option<String>,
    status: Arc<Mutex<Status>>,
    feeds: mpsc::UnboundedReceiver<Value>,
}

impl App {
    async fn new(speaker: &Speaker) -> Result<Self, String> {
        Self::open(&speaker.device, Access::default()).await
    }

    pub(crate) async fn open(device: &Device, access: Access) -> Result<Self, String> {
        let status: Arc<Mutex<Status>> = Arc::default();
        let (sender, feeds) = mpsc::unbounded_channel();
        let emit = Arc::new(move |event: &str, payload: Value| {
            if event == "castFeed" {
                sender.send(payload["castFeed"].clone()).unwrap();
            }
        });
        let device = device.clone();
        let (remote, pairing) = connect(device, access, Arc::clone(&status), emit).await?;
        Ok(Self {
            remote,
            pairing,
            status,
            feeds,
        })
    }

    /// Answers the next wish for audio with `song` from its position on.
    async fn feed(&mut self, song: &[u8]) -> i64 {
        let wish = self.feeds.recv().await.unwrap();
        let address = wish["address"].as_str().unwrap();
        let address = address.strip_prefix("tcp://").unwrap().to_owned();
        let position = wish["position"].as_i64().unwrap();
        let skipped = (position * 441 / 10) as usize * 4;
        let rest = song[skipped.min(song.len())..].to_vec();
        tokio::spawn(async move {
            let mut stream = TcpStream::connect(address).await.unwrap();
            let _ = stream.write_all(&rest).await;
        });
        position
    }

    pub(crate) async fn load(&mut self, song: &[u8]) -> Result<(), String> {
        let item = Item {
            url: "http://127.0.0.1:1/media/a".into(),
            mime: "audio/flac".into(),
            token: 5,
            title: "Song".into(),
            artist: "Artist".into(),
            album: String::new(),
            artwork: None,
            duration: Some(song.len() as i64 * 10 / (4 * 441)),
        };
        let remote = self.remote.clone();
        let (result, _) = tokio::join!(remote.ask(Control::Load(Box::new(item))), self.feed(song));
        result
    }

    pub(crate) fn snapshot(&self) -> Value {
        self.status.lock().unwrap().snapshot()
    }

    pub(crate) async fn until(&self, what: &str, wanted: impl Fn(&Value) -> bool) {
        let waiting = async {
            while !wanted(&self.snapshot()) {
                time::sleep(Duration::from_millis(10)).await;
            }
        };
        let result = time::timeout(Duration::from_secs(8), waiting).await;
        assert!(result.is_ok(), "{what}: {}", self.snapshot());
    }
}

/// A song in which every frame differs from the others.
pub(crate) fn song(seconds: f64) -> Vec<u8> {
    let samples = (seconds * 44_100.0) as u32;
    (0..samples).flat_map(u32::to_le_bytes).collect()
}

pub(crate) fn frames(song: &[u8]) -> Vec<Vec<u8>> {
    song.chunks(alac::PCM_BYTES).map(alac::encode).collect()
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn a_song_is_played_paused_sought_and_ended() {
    let speaker = Speaker::new(None).await;
    let mut app = App::new(&speaker).await.unwrap();
    assert_eq!(app.snapshot()["volume"], 0.5);
    assert_eq!(app.snapshot()["kind"], "airplay");
    let signed = speaker.requests("POST /auth-setup").remove(0);
    assert_eq!((signed.body.len(), signed.body[0]), (33, 1));
    let announced = speaker.requests("ANNOUNCE").remove(0).text();
    assert!(announced.contains("a=fmtp:96 352 0 16 40 10 14 2 255 0 0 44100\r\n"));
    let record = speaker.requests("RECORD").remove(0);
    assert!(record.headers.contains("Session: 7\r\n"));
    assert!(record.headers.contains("RTP-Info: seq="));

    let song = song(6.0);
    app.load(&song).await.unwrap();
    assert_eq!(app.snapshot()["state"], state::PAUSED);
    assert_eq!(app.snapshot()["token"], 5);
    assert!(speaker.heard.lock().unwrap().audio.is_empty());
    app.remote.ask(Control::Play).await.unwrap();
    app.until("plays", |s| s["position"].as_i64() > Some(400))
        .await;
    assert_eq!(app.snapshot()["state"], state::PLAYING);
    let told = speaker.requests("SET_PARAMETER");
    assert!(told[0].text().starts_with("progress: "));
    assert!(told[1].text().contains("Song"));

    app.remote.ask(Control::Pause).await.unwrap();
    let paused = app.snapshot();
    assert_eq!(paused["state"], state::PAUSED);
    assert_eq!(speaker.requests("FLUSH").len(), 1);
    time::sleep(Duration::from_millis(50)).await;
    let first = {
        let mut heard = speaker.heard.lock().unwrap();
        assert!(heard.clocks > 0);
        std::mem::take(&mut heard.audio)
    };
    let all = frames(&song);
    assert!(first[0].1);
    let sent = first.iter().map(|(_, _, payload)| payload);
    assert!(sent.eq(all.iter().take(first.len())));

    // On from where it was heard, not from where it was sent.
    app.remote.ask(Control::Play).await.unwrap();
    app.until("goes on", |s| {
        s["position"].as_i64() > paused["position"].as_i64()
    })
    .await;
    {
        let heard = speaker.heard.lock().unwrap();
        let (sequence, marked, payload) = &heard.audio[0];
        assert!(marked);
        assert_eq!(*sequence, first[first.len() - 1].0.wrapping_add(1));
        let at = all.iter().position(|frame| frame == payload).unwrap();
        let expected = paused["position"].as_f64().unwrap() / 1000.0 * 44_100.0 / 352.0;
        assert!((at as f64 - expected).abs() <= 2.0, "{at} {expected}");
    }

    let remote = app.remote.clone();
    let (sought, from) = tokio::join!(remote.ask(Control::Seek(5.0)), app.feed(&song));
    sought.unwrap();
    assert_eq!(from, 5000);
    app.until("plays on", |s| s["state"] == state::PLAYING)
        .await;
    assert!(app.snapshot()["position"].as_i64() >= Some(5000));
    app.until("ends", |s| s["finished"] == true).await;
    assert_eq!(app.snapshot()["position"], 6000);

    // Once more from the start.
    let (played, from) = tokio::join!(remote.ask(Control::Play), app.feed(&song));
    played.unwrap();
    assert_eq!(from, 0);
    app.until("plays again", |s| s["state"] == state::PLAYING)
        .await;
    remote.ask(Control::Volume(0.0)).await.unwrap();
    let last = speaker.requests("SET_PARAMETER").pop().unwrap();
    assert_eq!(last.text(), "volume: -144.000000\r\n");
    remote.ask(Control::Stop).await.unwrap();
    assert_eq!(app.snapshot()["token"], Value::Null);
    remote.ask(Control::Disconnect).await.unwrap();
    assert_eq!(speaker.requests("TEARDOWN").len(), 1);
    assert_eq!(app.snapshot()["connected"], false);
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn a_speaker_is_told_the_time_and_gets_lost_packets_again() {
    let speaker = Speaker::new(None).await;
    let mut app = App::new(&speaker).await.unwrap();
    let mut ask = [0; 32];
    ask[1] = 0xd2;
    ask[31] = 9;
    // The socket the clock comes from is the one the speaker knows of.
    let to = (speaker.device.host, speaker.port("timing_port"));
    speaker.timing.send_to(&ask, to).await.unwrap();
    let mut answer = [0; 64];
    let (length, _) = speaker.timing.recv_from(&mut answer).await.unwrap();
    assert_eq!((length, answer[1], answer[15]), (32, 0xd3, 9));

    let song = song(3.0);
    app.load(&song).await.unwrap();
    app.remote.ask(Control::Play).await.unwrap();
    app.until("plays", |s| s["position"].as_i64() > Some(0))
        .await;
    let (second, payload) = {
        let mut heard = speaker.heard.lock().unwrap();
        let (sequence, _, payload) = heard.audio[1].clone();
        heard.audio.clear();
        (sequence, payload)
    };
    let [high, low] = second.to_be_bytes();
    let again = [0x80, 0xd5, 0, 1, high, low, 0, 1];
    let to = (speaker.device.host, speaker.port("control_port"));
    speaker.control.send_to(&again, to).await.unwrap();
    time::sleep(Duration::from_millis(200)).await;
    let heard = speaker.heard.lock().unwrap();
    assert!(heard.audio.contains(&(second, false, payload)));
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn a_song_without_audio_is_refused_and_the_next_one_plays() {
    let speaker = Speaker::new(None).await;
    let mut app = App::new(&speaker).await.unwrap();
    let error = app.load(&[]).await.unwrap_err();
    assert!(error.contains("could not be decoded"), "{error}");
    assert!(app.remote.ask(Control::Play).await.is_err());
    app.load(&song(1.0)).await.unwrap();
    app.remote.ask(Control::Play).await.unwrap();
    app.until("ends", |s| s["finished"] == true).await;
}

#[tokio::test]
async fn a_speaker_that_wants_more_says_so() {
    for (refuse, reason) in [
        (("ANNOUNCE", "453 Not Enough Bandwidth"), "AIRPLAY_BUSY"),
        (
            ("ANNOUNCE", "401 Unauthorized"),
            "AIRPLAY_PASSWORD_REQUIRED",
        ),
        (
            ("POST /auth-setup", "470 Connection Authorization Required"),
            "AIRPLAY_PAIRING_REQUIRED",
        ),
    ] {
        let speaker = Speaker::new(Some(refuse)).await;
        let error = App::new(&speaker).await.err().unwrap();
        assert_eq!(error, reason);
    }
    // One without a volume to ask for gets a quiet one.
    let speaker = Speaker::new(Some(("GET_PARAMETER", "501 Not Implemented"))).await;
    let app = App::new(&speaker).await.unwrap();
    assert_eq!(app.snapshot()["volume"], 0.4);
    let set = speaker.requests("SET_PARAMETER").remove(0);
    assert_eq!(set.text(), "volume: -18.000000\r\n");
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn a_speaker_that_goes_away_ends_the_session() {
    let speaker = Speaker::new(Some(("SET_PARAMETER", "nonsense"))).await;
    let app = App::new(&speaker).await.unwrap();
    assert!(app.remote.ask(Control::Volume(0.3)).await.is_err());
    app.until("ends", |s| s["connected"] == false).await;
    assert!(app.snapshot()["reason"].as_str().is_some());
}

fn announced(kind: &str, instance: &str, txt: &[(&str, &str)]) -> Option<Device> {
    let service = ServiceInfo::new(kind, instance, "host.local.", "192.168.1.9", 7000, txt);
    device(&service.unwrap().as_resolved_service())
}

#[test]
fn speakers_are_found_by_their_name() {
    let find = |instance: &str, txt: &[(&str, &str)]| announced("_raop._tcp.local.", instance, txt);
    let found = find("AABBCCDDEEFF@Living Room", &[("et", "0,4"), ("am", "One")]).unwrap();
    assert_eq!(found.id, "airplay:AABBCCDDEEFF");
    assert_eq!(
        (found.name.as_str(), found.model.as_str()),
        ("Living Room", "One")
    );
    assert_eq!((found.port, found.airplay.signs), (7000, true));
    assert!(!find("AA@Hall", &[("et", "0,1")]).unwrap().airplay.signs);
    assert!(find("no address", &[]).is_none());
}

#[test]
fn a_receiver_says_what_it_takes() {
    let first = |txt: &[(&str, &str)]| {
        let found = announced("_raop._tcp.local.", "AABBCCDDEEFF@Den", txt).unwrap();
        let of = found.airplay;
        (of.classic, of.modern, of.coded, of.locked)
    };
    let homepod = ("ft", "0x4A7FCA00,0x3C354BD0");
    let speaker = ("am", "AudioAccessory5,1");
    assert_eq!(first(&[homepod, speaker]), (false, true, false, false));
    let asks = [homepod, ("am", "AppleTV6,2"), ("sf", "0x644")];
    assert_eq!(first(&asks), (false, true, true, false));
    let old = [("ft", "0x5A7FFFF7"), ("am", "AppleTV3,2")];
    assert_eq!(first(&old), (true, false, false, false));
    let sonos = [("ft", "0x445F8A00,0x1C340"), ("am", "One")];
    assert_eq!(first(&sonos), (true, true, false, false));
    assert_eq!(first(&[("pw", "true")]), (true, false, false, true));
    assert_eq!(first(&[("sf", "0x80")]), (true, false, false, true));

    let second = |features: &str| {
        let txt = [
            ("deviceid", "aa:bb:cc:dd:ee:ff"),
            ("features", features),
            ("model", "TV"),
        ];
        announced("_airplay._tcp.local.", "Den", &txt)
    };
    let found = second("0x7F8AD0,0x38BCF46").unwrap();
    assert_eq!(found.id, "airplay:AABBCCDDEEFF");
    assert_eq!((found.name.as_str(), found.model.as_str()), ("Den", "TV"));
    assert!(found.airplay.modern && !found.airplay.classic);
    // One that takes pictures only, and one of the first version.
    assert!(second("0x7F88D0,0x38BCF46").is_none());
    assert!(second("0x5A7FFFF7").is_none());
}

#[test]
fn both_names_of_a_receiver_are_one() {
    let devices: Arc<Mutex<std::collections::BTreeMap<String, Device>>> = Arc::default();
    let registry = Registry::new(Arc::clone(&devices), |_| {});
    let features = "0x445F8A00,0x1C340";
    let first = announced(
        "_raop._tcp.local.",
        "AABBCCDDEEFF@Den",
        &[("ft", features), ("et", "0,4")],
    );
    let second = announced(
        "_airplay._tcp.local.",
        "Den",
        &[("features", features), ("deviceid", "AA:BB:CC:DD:EE:FF")],
    );
    for order in [[&first, &second], [&second, &first]] {
        for device in order {
            registry.upsert(device.clone().unwrap());
        }
        let mut list = devices.lock().unwrap();
        assert_eq!(list.len(), 1);
        assert!(list.pop_first().unwrap().1.airplay.classic);
    }
}
