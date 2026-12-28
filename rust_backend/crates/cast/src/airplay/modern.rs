//! The start of a session of AirPlay 2, which HomePods, Apple TVs and most
//! TVs insist on: pairing first, then a sealed connection on which the
//! session and its audio are set up. The audio goes out as before, by the
//! clock of this device, but sealed too.
//!
//! What to send in which order was learned from pyatv (MIT License,
//! copyright Pierre Ståhl), <https://github.com/postlund/pyatv>.

use super::pairing::{self, Pairing};
use super::plist::{Value, map};
use super::rtsp::{self, Answer, CODE, Failure, PAIRING, PASSWORD, Rtsp};
use super::sealed::{Lock, Opener, Sealer};
use super::stream::{self, Ports, Stream};
use super::{Access, Alive, Opened, Task, alac, parameters, place, sockets};
use crate::discovery::Device;
use std::net::SocketAddr;
use std::sync::Arc;
use std::time::Duration;
use tokio::io::BufReader;
use tokio::net::TcpStream;
use tokio::sync::mpsc;
use tokio::time;

/// Receivers tell the app they speak AirPlay 2 with by this name.
const AGENT: &str = "AirPlay/550.10";
const LISTS: &str = "application/x-apple-binary-plist";
/// ALAC at 44.1 kHz with 16 bits in stereo.
const FORMAT: u64 = 1 << 18;

async fn call(device: &Device) -> Result<Rtsp, Failure> {
    let mut id = [0; 4];
    getrandom::fill(&mut id).map_err(|error| Failure::Lost(error.to_string()))?;
    let address = SocketAddr::new(device.host, device.port);
    Ok(Rtsp::connect(address, u32::from_be_bytes(id), AGENT).await?)
}

/// A paired connection, its secret, and the pairing where that is new.
async fn admit(
    device: &Device,
    access: &Access,
) -> Result<(Rtsp, Vec<u8>, Option<Pairing>), Failure> {
    let mut door = access.door.0.lock().await;
    // Where a code was shown is where it is best given.
    let waiting = door
        .take()
        .filter(|(id, _)| *id == device.id)
        .map(|(_, rtsp)| rtsp);
    let known = match (&access.code, &access.pairing) {
        (Some(code), _) => {
            let mut rtsp = match waiting {
                Some(rtsp) => rtsp,
                None => call(device).await?,
            };
            match pairing::pair(&mut rtsp, code).await {
                Ok(pairing) => Some((pairing, true)),
                // The wrong code, or one no longer shown.
                Err(Failure::Refused(453)) => return Err(Failure::Refused(453)),
                Err(Failure::Refused(_)) => None,
                Err(failure) => return Err(failure),
            }
        }
        (None, Some(text)) => Pairing::read(text).map(|pairing| (pairing, false)),
        _ => None,
    };
    if let Some((pairing, new)) = known {
        let mut rtsp = call(device).await?;
        match pairing::greet(&mut rtsp, &pairing).await {
            Ok(secret) => return Ok((rtsp, secret, new.then_some(pairing))),
            // The receiver has forgotten this app.
            Err(Failure::Refused(_)) => {}
            Err(failure) => return Err(failure),
        }
    }
    let locked = device.airplay.locked || access.password.is_some();
    if locked || !device.airplay.coded && access.code.is_none() {
        let code = access.password.as_deref();
        if locked && code.is_none() {
            return Err(Failure::Lost(PASSWORD.into()));
        }
        let mut rtsp = call(device).await?;
        match pairing::pass(&mut rtsp, code.unwrap_or(pairing::OPEN)).await {
            Ok(secret) => return Ok((rtsp, secret, None)),
            Err(Failure::Refused(453)) => return Err(Failure::Refused(453)),
            Err(Failure::Refused(_)) if locked => return Err(Failure::Lost(PASSWORD.into())),
            Err(Failure::Refused(_)) => {}
            Err(failure) => return Err(failure),
        }
    }
    let mut rtsp = call(device).await?;
    match pairing::show_code(&mut rtsp).await {
        Ok(()) => {
            *door = Some((device.id.clone(), rtsp));
            Err(Failure::Lost(CODE.into()))
        }
        // It has no code to show, and wants to know the sender better.
        Err(Failure::Refused(_)) => Err(Failure::Lost(PAIRING.into())),
        Err(failure) => Err(failure),
    }
}

async fn set_up(rtsp: &mut Rtsp, body: &Value) -> Result<Value, Failure> {
    let answer: Answer = rtsp
        .ask("SETUP", &[("Content-Type", LISTS)], &body.encode())
        .await?;
    Value::decode(&answer.body).ok_or_else(|| Failure::Lost(super::NOWHERE.into()))
}

pub(super) async fn open(device: &Device, access: &Access) -> Result<Opened, Failure> {
    let (mut rtsp, secret, pairing) = admit(device, access).await?;
    let key = |salt: &str, info: &str| pairing::derive(&secret, salt, info);
    rtsp.seal(
        &key("Control-Salt", "Control-Write-Encryption-Key"),
        &key("Control-Salt", "Control-Read-Encryption-Key"),
    );

    // Speakers tell here how loud they are set.
    let volume = match rtsp.request("GET", "/info", &[], &[]).await {
        Ok(answer) => Value::decode(&answer.body)
            .and_then(|info| info.get("initialVolume")?.number())
            .map(super::slider),
        Err(Failure::Refused(_)) => None,
        Err(failure) => return Err(failure),
    };

    let mut random = [0; 60];
    getrandom::fill(&mut random).map_err(|error| Failure::Lost(error.to_string()))?;
    let (audio_key, rest) = random.split_first_chunk::<32>().expect("enough");
    let (session, rest) = rest.split_first_chunk::<16>().expect("enough");
    let (address, rest) = rest.split_first_chunk::<6>().expect("enough");
    // An address nobody has, marked as made up.
    let address = [&[address[0] & 0xfc | 2], &address[1..]].concat();
    let address: Vec<String> = address.iter().map(|byte| format!("{byte:02X}")).collect();
    let address = address.join(":");
    let id = u32::from_be_bytes(rest[..4].try_into().expect("four bytes"));

    let host = device.host;
    let sockets = sockets(rtsp.local()).await?;
    let clock = Task::spawn(stream::keep_time(sockets.timing, host));
    let answer = set_up(
        &mut rtsp,
        &map([
            ("deviceID", address.as_str().into()),
            ("macAddress", address.as_str().into()),
            ("sessionUUID", uuid(session).as_str().into()),
            ("timingPort", u64::from(sockets.timing_port).into()),
            ("timingProtocol", "NTP".into()),
            ("isMultiSelectAirPlay", true.into()),
            ("groupContainsGroupLeader", false.into()),
            ("name", "Coda".into()),
            ("statsCollectionEnabled", false.into()),
        ]),
    )
    .await?;
    let mut tasks = vec![clock];
    if let Some(port) = answer.port("eventPort") {
        // The receiver writes here, so the names of the keys are turned.
        let lock = Lock::new(&key("Events-Salt", "Events-Read-Encryption-Key"));
        let theirs = Lock::new(&key("Events-Salt", "Events-Write-Encryption-Key"));
        // The next step can wait for this connection.
        if let Some(line) = reach(SocketAddr::new(host, port)).await {
            tasks.push(Task::spawn(hear_out(line, lock, theirs)));
        }
    }

    let answer = set_up(
        &mut rtsp,
        &map([(
            "streams",
            Value::List(vec![map([
                ("type", 96_u64.into()),
                ("audioFormat", FORMAT.into()),
                ("audioMode", "default".into()),
                ("ct", 2_u64.into()),
                ("sr", 44_100_u64.into()),
                ("spf", (alac::FRAMES as u64).into()),
                ("shk", Value::Data(audio_key.to_vec())),
                ("controlPort", u64::from(sockets.control_port).into()),
                ("latencyMin", 11_025_u64.into()),
                ("latencyMax", 88_200_u64.into()),
                ("isMedia", true.into()),
                ("supportsDynamicStreamID", false.into()),
                ("streamConnectionID", u64::from(id).into()),
            ])]),
        )]),
    )
    .await?;
    let agreed = answer.get("streams").and_then(Value::first);
    let port = |name| agreed.and_then(|stream| stream.port(name));
    let (Some(audio), Some(control)) = (port("dataPort"), port("controlPort")) else {
        return Err(Failure::Lost(super::NOWHERE.into()));
    };

    let (teller, events) = mpsc::unbounded_channel();
    let stream = Stream::new(teller, Some(audio_key))?;
    rtsp.ask("RECORD", &[], &[]).await?;
    let headers = [("Range", "npt=0-"), ("RTP-Info", &place(stream.mark()))];
    let _ = rtsp.ask("FLUSH", &headers, &[]).await;
    let ports = Ports {
        audio: SocketAddr::new(host, audio),
        control: SocketAddr::new(host, control),
    };
    let sending = stream::send(Arc::clone(&stream), sockets.audio, sockets.control, ports);
    tasks.push(Task::spawn(sending));
    let volume = match volume {
        Some(volume) => Some(volume),
        None => match parameters(&mut rtsp, "GET_PARAMETER", "volume\r\n").await {
            Ok(answer) => super::level(&answer.body),
            Err(_) => None,
        },
    };
    Ok(Opened {
        rtsp,
        stream,
        events,
        volume,
        alive: Alive::Feedback,
        tasks,
        pairing: pairing.map(|pairing| pairing.write()),
    })
}

fn uuid(bytes: &[u8; 16]) -> String {
    let hex: String = bytes.iter().map(|byte| format!("{byte:02X}")).collect();
    let part = |from: usize, to: usize| &hex[from..to];
    [
        part(0, 8),
        part(8, 12),
        part(12, 16),
        part(16, 20),
        part(20, 32),
    ]
    .join("-")
}

/// Some open the door a moment after they have named it.
async fn reach(address: SocketAddr) -> Option<TcpStream> {
    for _ in 0..5 {
        let line = time::timeout(Duration::from_secs(2), TcpStream::connect(address)).await;
        match line {
            Ok(Ok(line)) => return Some(line),
            Ok(Err(_)) => time::sleep(Duration::from_millis(400)).await,
            Err(_) => return None,
        }
    }
    None
}

/// Agrees to whatever the receiver says, which ends the session when nobody
/// listens.
async fn hear_out(line: TcpStream, writing: Lock, reading: Lock) {
    let (reader, writer) = line.into_split();
    let mut reader = BufReader::new(Opener::new(reader, Some(reading)));
    let mut writer = Sealer {
        inner: writer,
        lock: Some(writing),
    };
    while let Ok((first, request)) = rtsp::read_message(&mut reader).await {
        let protocol = first.split(' ').next_back().unwrap_or("RTSP/1.0");
        let mut answer = format!("{protocol} 200 OK\r\nContent-Length: 0\r\nAudio-Latency: 0\r\n");
        for name in ["Server", "CSeq"] {
            if let Some(value) = request.header(name) {
                answer.push_str(&format!("{name}: {value}\r\n"));
            }
        }
        answer.push_str("\r\n");
        if writer.send(answer.as_bytes()).await.is_err() {
            return;
        }
    }
}
