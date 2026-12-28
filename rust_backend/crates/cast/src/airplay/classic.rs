//! The start of a session of AirPlay 1.

use super::rtsp::{self, Failure, Rtsp};
use super::stream::{self, Ports, Stream};
use super::{Access, Alive, Opened, Task, alac, parameters, place, sockets};
use crate::discovery::Device;
use std::net::SocketAddr;
use std::sync::Arc;
use tokio::sync::mpsc;

pub(super) async fn open(device: &Device, access: &Access) -> Result<Opened, Failure> {
    let mut random = [0; 36];
    getrandom::fill(&mut random).map_err(|error| Failure::Lost(error.to_string()))?;
    let (key, id) = random.split_at(32);
    let id = u32::from_be_bytes(id.try_into().expect("four bytes"));
    let address = SocketAddr::new(device.host, device.port);
    let mut rtsp = Rtsp::connect(address, id, "Coda/1.0").await?;
    rtsp.admit(access.password.clone());
    match rtsp.request("OPTIONS", "*", &[], &[]).await {
        // Whether there is more to do shows with the next request.
        Ok(_) | Err(Failure::Refused(_)) => {}
        Err(failure) => return Err(failure),
    }
    if device.airplay.signs {
        // The receiver signs our key, which is of interest to no one here.
        // It takes no session before that.
        let body = [&[1], key].concat();
        let headers = [("Content-Type", "application/octet-stream")];
        rtsp.request("POST", "/auth-setup", &headers, &body).await?;
    }

    let (local, host) = (rtsp.local(), device.host);
    let session = format!(
        "v=0\r\no=iTunes {id} 0 IN IP4 {local}\r\ns=iTunes\r\nc=IN IP4 {host}\r\nt=0 0\r\n\
         m=audio 0 RTP/AVP 96\r\na=rtpmap:96 AppleLossless\r\n\
         a=fmtp:96 {} 0 16 40 10 14 2 255 0 0 44100\r\n",
        alac::FRAMES
    );
    let headers = [("Content-Type", "application/sdp")];
    rtsp.ask("ANNOUNCE", &headers, session.as_bytes()).await?;

    let sockets = sockets(local).await?;
    let transport = format!(
        "RTP/AVP/UDP;unicast;interleaved=0-1;mode=record;control_port={};timing_port={}",
        sockets.control_port, sockets.timing_port,
    );
    // The receiver asks for the time as soon as it knows where.
    let clock = Task::spawn(stream::keep_time(sockets.timing, host));
    let answer = rtsp.ask("SETUP", &[("Transport", &transport)], &[]).await?;
    rtsp.join(&answer);
    let agreed = answer.header("Transport").unwrap_or_default();
    let (Some(audio), Some(control)) = (
        rtsp::port(agreed, "server_port"),
        rtsp::port(agreed, "control_port"),
    ) else {
        return Err(Failure::Lost(super::NOWHERE.into()));
    };

    let (teller, events) = mpsc::unbounded_channel();
    let stream = Stream::new(teller, None)?;
    let headers = [("Range", "npt=0-"), ("RTP-Info", &place(stream.mark()))];
    rtsp.ask("RECORD", &headers, &[]).await?;
    let ports = Ports {
        audio: SocketAddr::new(host, audio),
        control: SocketAddr::new(host, control),
    };
    let sending = stream::send(Arc::clone(&stream), sockets.audio, sockets.control, ports);
    let volume = match parameters(&mut rtsp, "GET_PARAMETER", "volume\r\n").await {
        Ok(answer) => super::level(&answer.body),
        Err(_) => None,
    };
    Ok(Opened {
        rtsp,
        stream,
        events,
        volume,
        alive: Alive::Options,
        tasks: vec![clock, Task::spawn(sending)],
        pairing: None,
    })
}
