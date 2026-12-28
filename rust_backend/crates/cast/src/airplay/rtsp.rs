//! The control connection: RTSP requests over TCP, one at a time, each
//! answered in order.

use super::sealed::{Lock, Opener, Sealer};
use md5::{Digest, Md5};
use std::net::{IpAddr, SocketAddr};
use std::time::Duration;
use tokio::io::{AsyncBufRead, AsyncBufReadExt, AsyncReadExt, BufReader};
use tokio::net::TcpStream;
use tokio::net::tcp::{OwnedReadHalf, OwnedWriteHalf};
use tokio::time;

const TIMEOUT: Duration = Duration::from_secs(8);
/// More than any receiver says; the largest answer is a signature.
const LARGEST: usize = 64 * 1024;

pub(crate) const PAIRING: &str = "AIRPLAY_PAIRING_REQUIRED";
pub(crate) const CODE: &str = "AIRPLAY_CODE_REQUIRED";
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

impl From<String> for Failure {
    fn from(reason: String) -> Self {
        Self::Lost(reason)
    }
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

/// What a receiver with a password wants to have it proven with.
struct Realm {
    name: String,
    nonce: String,
}

pub(crate) struct Rtsp {
    reader: BufReader<Opener<OwnedReadHalf>>,
    writer: Sealer<OwnedWriteHalf>,
    local: IpAddr,
    agent: &'static str,
    password: Option<String>,
    realm: Option<Realm>,
    sequence: u32,
    uri: String,
    session: Option<String>,
    /// Name this app and this session to the receiver; both are random.
    client: String,
    remote: u32,
    lost: bool,
}

impl Rtsp {
    pub(crate) async fn connect(
        address: SocketAddr,
        id: u32,
        agent: &'static str,
    ) -> Result<Self, String> {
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
        let (reader, writer) = stream.into_split();
        Ok(Self {
            reader: BufReader::new(Opener::new(reader, None)),
            writer: Sealer {
                inner: writer,
                lock: None,
            },
            local,
            agent,
            password: None,
            realm: None,
            sequence: 0,
            uri: format!("rtsp://{host}/{id}"),
            session: None,
            client: client.iter().map(|byte| format!("{byte:02X}")).collect(),
            remote: u32::from_be_bytes(remote.try_into().expect("four bytes")),
            lost: false,
        })
    }

    pub(crate) fn local(&self) -> IpAddr {
        self.local
    }

    /// The password to give when asked for one.
    pub(crate) fn admit(&mut self, password: Option<String>) {
        self.password = password;
    }

    /// From here on everything goes sealed.
    pub(crate) fn seal(&mut self, writing: &[u8; 32], reading: &[u8; 32]) {
        self.writer.lock = Some(Lock::new(writing));
        self.reader.get_mut().lock = Some(Lock::new(reading));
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
        let mut result = time::timeout(TIMEOUT, self.exchange(method, uri, headers, body)).await;
        if let Ok(Ok((401, answer))) = &result
            && self.password.is_some()
            && let Some(realm) = Realm::read(answer)
        {
            // Asked anew, a receiver may have a new number to count with.
            self.realm = Some(realm);
            result = time::timeout(TIMEOUT, self.exchange(method, uri, headers, body)).await;
        }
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
            "{method} {uri} RTSP/1.0\r\nCSeq: {}\r\nUser-Agent: {}\r\n\
             Client-Instance: {id}\r\nDACP-ID: {id}\r\nActive-Remote: {}\r\n",
            self.sequence,
            self.agent,
            self.remote,
            id = self.client,
        );
        if let Some(session) = &self.session {
            head.push_str(&format!("Session: {session}\r\n"));
        }
        if let (Some(realm), Some(password)) = (&self.realm, &self.password) {
            let proof = realm.prove(password, method, uri);
            head.push_str(&format!("Authorization: {proof}\r\n"));
        }
        for (name, value) in headers {
            head.push_str(&format!("{name}: {value}\r\n"));
        }
        if !body.is_empty() {
            head.push_str(&format!("Content-Length: {}\r\n", body.len()));
        }
        head.push_str("\r\n");
        let message = [head.as_bytes(), body].concat();
        self.writer.send(&message).await.map_err(|_| SILENT)?;
        read_answer(&mut self.reader).await
    }
}

impl Realm {
    fn read(answer: &Answer) -> Option<Self> {
        let wish = answer.header("WWW-Authenticate")?;
        let field = |name: &str| {
            let (_, rest) = wish.split_once(&format!("{name}=\""))?;
            rest.split_once('"').map(|(value, _)| value.to_owned())
        };
        Some(Self {
            name: field("realm")?,
            nonce: field("nonce")?,
        })
    }

    fn prove(&self, password: &str, method: &str, uri: &str) -> String {
        const USER: &str = "iTunes";
        let hash = |text: String| -> String {
            let sum = Md5::digest(text.as_bytes());
            sum.iter().map(|byte| format!("{byte:02x}")).collect()
        };
        let Self { name, nonce } = self;
        let who = hash(format!("{USER}:{name}:{password}"));
        let what = hash(format!("{method}:{uri}"));
        let proof = hash(format!("{who}:{nonce}:{what}"));
        format!(
            "Digest username=\"{USER}\", realm=\"{name}\", nonce=\"{nonce}\", \
             uri=\"{uri}\", response=\"{proof}\""
        )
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

/// One message: its first line, then the headers and the body. The receiver
/// sends requests too, on a connection of their own.
pub(crate) async fn read_message(
    stream: &mut (impl AsyncBufRead + Unpin),
) -> Result<(String, Answer), &'static str> {
    let mut left = LARGEST as u64;
    let first = read_line(stream, &mut left).await?;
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
    Ok((first, answer))
}

async fn read_answer(
    stream: &mut (impl AsyncBufRead + Unpin),
) -> Result<(u16, Answer), &'static str> {
    let (status, answer) = read_message(stream).await?;
    let mut words = status.split(' ');
    let known = words
        .next()
        .is_some_and(|word| word.starts_with("RTSP/") || word.starts_with("HTTP/"));
    let code = words.next().and_then(|code| code.parse().ok());
    match code {
        Some(code) if known => Ok((code, answer)),
        _ => Err(INVALID),
    }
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

    /// The example of RFC 2617 has another user, so this one was made with
    /// Python's hashlib.
    #[test]
    fn a_password_is_proven_and_not_sent() {
        let answer = Answer {
            headers: vec![(
                "WWW-Authenticate".into(),
                "Digest realm=\"raop\", nonce=\"0123\"".into(),
            )],
            body: Vec::new(),
        };
        let realm = Realm::read(&answer).unwrap();
        assert_eq!(
            realm.prove("secret", "ANNOUNCE", "rtsp://192.0.2.1/7"),
            "Digest username=\"iTunes\", realm=\"raop\", nonce=\"0123\", \
             uri=\"rtsp://192.0.2.1/7\", response=\"f28615e683e04cc07351c637b07b91e2\""
        );
    }

    #[test]
    fn refusals_say_what_to_do() {
        assert_eq!(String::from(Failure::Refused(403)), PAIRING);
        assert_eq!(String::from(Failure::Refused(453)), BUSY);
        assert_eq!(String::from(Failure::Refused(401)), PASSWORD);
    }
}
