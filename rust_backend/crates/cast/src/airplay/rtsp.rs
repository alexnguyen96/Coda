//! The control connection of AirPlay 1: RTSP requests over TCP, one at a
//! time, each answered in order.

use std::net::{IpAddr, SocketAddr};
use std::time::Duration;
use tokio::io::{AsyncBufRead, AsyncBufReadExt, AsyncReadExt, AsyncWriteExt, BufStream};
use tokio::net::TcpStream;
use tokio::time;

const TIMEOUT: Duration = Duration::from_secs(8);
/// More than any receiver says; the largest answer is a signature.
const LARGEST: usize = 64 * 1024;

pub(crate) const PAIRING: &str = "AIRPLAY_PAIRING_REQUIRED";
pub(crate) const PASSWORD: &str = "AIRPLAY_PASSWORD_REQUIRED";
pub(crate) const BUSY: &str = "AIRPLAY_BUSY";
const SILENT: &str = "The AirPlay device did not respond";
const INVALID: &str = "The AirPlay device sent an unexpected answer";

#[derive(Debug)]
pub(crate) enum Failure {
    /// The connection is of no more use.
    Lost(String),
    /// The receiver answered no.
    Refused(u16),
}

impl From<Failure> for String {
    fn from(failure: Failure) -> Self {
        match failure {
            Failure::Lost(reason) => reason,
            Failure::Refused(401) => PASSWORD.into(),
            // Apple's own devices want a pairing before anything else.
            Failure::Refused(403 | 470) => PAIRING.into(),
            Failure::Refused(453) => BUSY.into(),
            Failure::Refused(code) => format!("The AirPlay device rejected the request ({code})"),
        }
    }
}

pub(crate) struct Answer {
    headers: Vec<(String, String)>,
    pub(crate) body: Vec<u8>,
}

impl Answer {
    pub(crate) fn header(&self, name: &str) -> Option<&str> {
        self.headers
            .iter()
            .find(|(key, _)| key.eq_ignore_ascii_case(name))
            .map(|(_, value)| value.as_str())
    }
}

pub(crate) struct Rtsp {
    stream: BufStream<TcpStream>,
    sequence: u32,
    uri: String,
    session: Option<String>,
    /// Name this app and this session to the receiver; both are random.
    client: String,
    remote: u32,
    lost: bool,
}

impl Rtsp {
    pub(crate) async fn connect(address: SocketAddr, id: u32) -> Result<Self, String> {
        let stream = time::timeout(TIMEOUT, TcpStream::connect(address))
            .await
            .ok()
            .and_then(Result::ok)
            .ok_or(SILENT)?;
        let _ = stream.set_nodelay(true);
        let local = stream.local_addr().map_err(|_| SILENT)?.ip();
        let host = match local {
            IpAddr::V4(ip) => ip.to_string(),
            IpAddr::V6(ip) => format!("[{ip}]"),
        };
        let mut random = [0; 12];
        getrandom::fill(&mut random).map_err(|error| error.to_string())?;
        let (client, remote) = random.split_at(8);
        Ok(Self {
            stream: BufStream::new(stream),
            sequence: 0,
            uri: format!("rtsp://{host}/{id}"),
            session: None,
            client: client.iter().map(|byte| format!("{byte:02X}")).collect(),
            remote: u32::from_be_bytes(remote.try_into().expect("four bytes")),
            lost: false,
        })
    }

    pub(crate) fn local(&self) -> Result<IpAddr, String> {
        let address = self.stream.get_ref().local_addr();
        Ok(address.map_err(|_| SILENT)?.ip())
    }

    /// Later requests belong to the session the receiver has named.
    pub(crate) fn join(&mut self, answer: &Answer) {
        self.session = answer
            .header("Session")
            .map(|id| id.split(';').next().unwrap_or(id).trim().to_owned());
    }

    pub(crate) fn is_lost(&self) -> bool {
        self.lost
    }

    /// One request about the session.
    pub(crate) async fn ask(
        &mut self,
        method: &str,
        headers: &[(&str, &str)],
        body: &[u8],
    ) -> Result<Answer, Failure> {
        let uri = self.uri.clone();
        self.request(method, &uri, headers, body).await
    }

    pub(crate) async fn request(
        &mut self,
        method: &str,
        uri: &str,
        headers: &[(&str, &str)],
        body: &[u8],
    ) -> Result<Answer, Failure> {
        if self.lost {
            return Err(Failure::Lost(SILENT.into()));
        }
        let result = time::timeout(TIMEOUT, self.exchange(method, uri, headers, body)).await;
        match result {
            Ok(Ok((200..=299, answer))) => Ok(answer),
            Ok(Ok((code, _))) => Err(Failure::Refused(code)),
            Ok(Err(reason)) => {
                self.lost = true;
                Err(Failure::Lost(reason.into()))
            }
            // A late answer would be taken for that of the next request.
            Err(_) => {
                self.lost = true;
                Err(Failure::Lost(SILENT.into()))
            }
        }
    }

    async fn exchange(
        &mut self,
        method: &str,
        uri: &str,
        headers: &[(&str, &str)],
        body: &[u8],
    ) -> Result<(u16, Answer), &'static str> {
        self.sequence += 1;
        let mut head = format!(
            "{method} {uri} RTSP/1.0\r\nCSeq: {}\r\nUser-Agent: Coda/1.0\r\n\
             Client-Instance: {id}\r\nDACP-ID: {id}\r\nActive-Remote: {}\r\n",
            self.sequence,
            self.remote,
            id = self.client,
        );
        if let Some(session) = &self.session {
            head.push_str(&format!("Session: {session}\r\n"));
        }
        for (name, value) in headers {
            head.push_str(&format!("{name}: {value}\r\n"));
        }
        if !body.is_empty() {
            head.push_str(&format!("Content-Length: {}\r\n", body.len()));
        }
        head.push_str("\r\n");
        let stream = &mut self.stream;
        stream
            .write_all(head.as_bytes())
            .await
            .map_err(|_| SILENT)?;
        stream.write_all(body).await.map_err(|_| SILENT)?;
        stream.flush().await.map_err(|_| SILENT)?;
        read_answer(stream).await
    }
}

async fn read_line(
    stream: &mut (impl AsyncBufRead + Unpin),
    left: &mut u64,
) -> Result<String, &'static str> {
    let mut bytes = Vec::new();
    let read = stream
        .take(*left)
        .read_until(b'\n', &mut bytes)
        .await
        .map_err(|_| SILENT)?;
    *left -= read as u64;
    if !bytes.ends_with(b"\n") {
        return Err(if read == 0 { SILENT } else { INVALID });
    }
    String::from_utf8(bytes)
        .map(|text| text.trim_end().to_owned())
        .map_err(|_| INVALID)
}

async fn read_answer(
    stream: &mut (impl AsyncBufRead + Unpin),
) -> Result<(u16, Answer), &'static str> {
    let mut left = LARGEST as u64;
    let status = read_line(stream, &mut left).await?;
    let mut words = status.split(' ');
    let known = words
        .next()
        .is_some_and(|word| word.starts_with("RTSP/") || word.starts_with("HTTP/"));
    let code = words.next().and_then(|code| code.parse().ok());
    let (true, Some(code)) = (known, code) else {
        return Err(INVALID);
    };
    let mut headers = Vec::new();
    loop {
        let text = read_line(stream, &mut left).await?;
        if text.is_empty() {
            break;
        }
        if let Some((name, value)) = text.split_once(':') {
            headers.push((name.trim().to_owned(), value.trim().to_owned()));
        }
    }
    let mut answer = Answer {
        headers,
        body: Vec::new(),
    };
    let length = match answer.header("Content-Length") {
        Some(length) => length.parse::<usize>().map_err(|_| INVALID)?,
        None => 0,
    };
    if length > LARGEST {
        return Err(INVALID);
    }
    answer.body = vec![0; length];
    stream
        .read_exact(&mut answer.body)
        .await
        .map_err(|_| SILENT)?;
    Ok((code, answer))
}

/// A value of a list such as `RTP/AVP/UDP;server_port=6000;control_port=6001`.
pub(crate) fn port(transport: &str, name: &str) -> Option<u16> {
    transport
        .split(';')
        .filter_map(|part| part.trim().split_once('='))
        .find(|(key, _)| *key == name)
        .and_then(|(_, value)| value.parse().ok())
        .filter(|port| *port != 0)
}

/// What plays, in the tagged form iTunes shares it in.
pub(crate) fn song_tags(title: &str, artist: &str, album: &str) -> Vec<u8> {
    fn tag(name: &[u8; 4], value: &[u8]) -> Vec<u8> {
        let mut out = name.to_vec();
        out.extend((value.len() as u32).to_be_bytes());
        out.extend(value);
        out
    }
    let mut items = tag(b"mikd", &[2]);
    for (name, value) in [(b"minm", title), (b"asar", artist), (b"asal", album)] {
        if !value.is_empty() {
            items.extend(tag(name, value.as_bytes()));
        }
    }
    tag(b"mlit", &items)
}

#[cfg(test)]
mod tests {
    use super::*;

    async fn read(text: &str) -> Result<(u16, Answer), &'static str> {
        read_answer(&mut std::io::Cursor::new(text.as_bytes().to_vec())).await
    }

    #[tokio::test]
    async fn answers_are_read_whole_and_no_further() {
        let (code, answer) =
            read("RTSP/1.0 200 OK\r\ncseq: 3\r\nContent-Length: 4\r\n\r\nbodyRTSP/1.0 500")
                .await
                .unwrap();
        assert_eq!((code, answer.body.as_slice()), (200, b"body".as_slice()));
        assert_eq!(answer.header("CSeq"), Some("3"));
        for wrong in [
            "",
            "RTSP/1.0 200 OK\r\n",
            "nonsense\r\n\r\n",
            "RTSP/1.0 200 OK\r\nContent-Length: 99999999\r\n\r\n",
            "RTSP/1.0 200 OK\r\nContent-Length: 9\r\n\r\nshort",
        ] {
            assert!(read(wrong).await.is_err(), "{wrong}");
        }
    }

    #[test]
    fn ports_and_tags() {
        let transport = "RTP/AVP/UDP;unicast;server_port=6000;control_port=6001;timing_port=0";
        assert_eq!(port(transport, "server_port"), Some(6000));
        assert_eq!(port(transport, "control_port"), Some(6001));
        assert_eq!(port(transport, "timing_port"), None);
        assert_eq!(
            song_tags("Ab", "", ""),
            b"mlit\0\0\0\x13mikd\0\0\0\x01\x02minm\0\0\0\x02Ab"
        );
    }

    #[test]
    fn refusals_say_what_to_do() {
        assert_eq!(String::from(Failure::Refused(403)), PAIRING);
        assert_eq!(String::from(Failure::Refused(453)), BUSY);
        assert_eq!(String::from(Failure::Refused(401)), PASSWORD);
    }
}
