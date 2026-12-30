use std::net::TcpListener;
use std::thread::JoinHandle;

use super::*;

const WELCOME: &[u8] = b"";

fn go() -> Result<(), String> {
    Ok(())
}

/// An access point for one client: agrees on keys, checks the sign-in, and
/// then answers each packet with what `reply` gives.
fn access_point(
    login: impl FnOnce(&[u8]) -> (u8, Vec<u8>) + Send + 'static,
    mut reply: impl FnMut(u8, Vec<u8>) -> Vec<(u8, Vec<u8>)> + Send + 'static,
) -> (String, JoinHandle<()>) {
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let address = listener.local_addr().unwrap().to_string();
    let server = std::thread::spawn(move || {
        let (mut stream, _) = listener.accept().unwrap();
        let mut talk = vec![0; 2];
        stream.read_exact(&mut talk).unwrap();
        assert_eq!(talk, [0, 4]);
        let mut size = [0; 4];
        stream.read_exact(&mut size).unwrap();
        let mut hello = vec![0; u32::from_be_bytes(size) as usize - 6];
        stream.read_exact(&mut hello).unwrap();
        talk.extend_from_slice(&size);
        talk.extend_from_slice(&hello);
        let theirs = bytes_at(&hello, &[50, 10, 10]).unwrap();
        assert_eq!(bytes_at(&hello, &[60]).unwrap().len(), 16);

        let prime = BigUint::from_bytes_be(&PRIME);
        let secret = BigUint::from(123_456_789u32);
        let public = BigUint::from(2u8).modpow(&secret, &prime).to_bytes_be();
        let shared = BigUint::from_bytes_be(theirs)
            .modpow(&secret, &prime)
            .to_bytes_be();
        let challenge = Writer::default()
            .message(
                10,
                Writer::default().message(
                    10,
                    Writer::default()
                        .message(10, Writer::default().bytes(10, public).bytes(30, "signed")),
                ),
            )
            .finish();
        let mut packet = (challenge.len() as u32 + 4).to_be_bytes().to_vec();
        packet.extend_from_slice(&challenge);
        talk.extend_from_slice(&packet);
        stream.write_all(&packet).unwrap();

        let (proof, receive, send) = session_keys(&shared, &talk);
        // A client that does not trust the server leaves here.
        let Ok(answer) = read_plain(&mut stream, &mut Vec::new()) else {
            return;
        };
        assert_eq!(bytes_at(&answer, &[10, 10, 10]), Some(&proof[..]));
        let (mut sender, mut receiver) = (Sender::new(&send), Receiver::new(&receive));

        let (kind, payload) = receiver.receive(&mut stream).unwrap();
        assert_eq!(kind, packet::LOGIN);
        let (kind, payload) = login(&payload);
        sender.send(&mut stream, kind, &payload).unwrap();
        while let Ok((kind, payload)) = receiver.receive(&mut stream) {
            for (kind, payload) in reply(kind, payload) {
                sender.send(&mut stream, kind, &payload).unwrap();
            }
        }
    });
    (address, server)
}

fn open(address: String) -> Result<Link, Failure> {
    Link::open_trusting(&[address], "token", "device", |_, signature| {
        signature == b"signed"
    })
}

fn product(plan: &str) -> (u8, Vec<u8>) {
    let xml = format!("<products><product><type>{plan}</type></product></products>");
    (packet::PRODUCT, xml.into_bytes())
}

fn answer_to(request: &[u8], kind: u8, answer: &[u8]) -> (u8, Vec<u8>) {
    (kind, [&request[36..40], answer].concat())
}

#[test]
fn signs_in_and_gets_the_keys_of_songs() {
    let (address, server) = access_point(
        |login| {
            assert_eq!(number_in(bytes_at(login, &[10]).unwrap(), 20), Some(TOKEN));
            assert_eq!(bytes_at(login, &[10, 30]), Some(&b"token"[..]));
            assert_eq!(bytes_at(login, &[50, 100]), Some(&b"device"[..]));
            (packet::WELCOME, WELCOME.to_vec())
        },
        |kind, payload| match kind {
            packet::REQUEST_KEY => {
                assert_eq!(
                    (&payload[..20], &payload[20..36]),
                    (&[7; 20][..], &[3; 16][..])
                );
                let mut answers = Vec::new();
                if payload[36..40] == [0; 4] {
                    answers.push(product("premium"));
                    answers.push((packet::PING, vec![0; 4]));
                    // An answer nobody waits for.
                    answers.push((packet::KEY, [&[0, 0, 0, 9][..], &[1; 16]].concat()));
                }
                answers.push(answer_to(&payload, packet::KEY, &[payload[39]; 16]));
                answers
            }
            kind => {
                assert_eq!(kind, packet::PONG);
                Vec::new()
            }
        },
    );
    let link = open(address).unwrap();
    assert!(link.is_open());
    assert_eq!(link.key(&[3; 16], &[7; 20], &go).unwrap(), [0; 16]);
    assert_eq!(link.key(&[3; 16], &[7; 20], &go).unwrap(), [1; 16]);
    drop(link);
    server.join().unwrap();
}

#[test]
fn tells_why_there_is_no_key() {
    let refusal = |code: u8| {
        let (address, _) = access_point(
            |_| (packet::WELCOME, WELCOME.to_vec()),
            move |_, payload| {
                vec![
                    product("premium"),
                    answer_to(&payload, packet::KEY_ERROR, &[0, code]),
                ]
            },
        );
        let link = open(address).unwrap();
        link.key(&[3; 16], &[7; 20], &go).unwrap_err()
    };
    assert!(matches!(refusal(1), Failure::Refused));
    assert!(matches!(refusal(2), Failure::RateLimited));
}

#[test]
fn asks_for_no_key_without_premium() {
    let mut plan = Some(product("free"));
    let (address, _) = access_point(
        |_| (packet::WELCOME, WELCOME.to_vec()),
        move |kind, _| {
            assert_eq!(kind, packet::PONG);
            plan.take().into_iter().collect()
        },
    );
    let link = open(address).unwrap();
    // The server tells the plan by itself; here a packet makes it.
    link.shared.send(packet::PONG, &[0; 4]).unwrap();
    let error = link.key(&[3; 16], &[7; 20], &go).unwrap_err();
    assert!(matches!(error, Failure::Premium));
}

#[test]
fn tells_why_it_cannot_sign_in() {
    let failure = |code: u64| {
        let (address, _) = access_point(
            move |_| {
                let payload = Writer::default().number(10, code).finish();
                (packet::LOGIN_FAILED, payload)
            },
            |_, _| Vec::new(),
        );
        open(address).err().unwrap()
    };
    assert!(matches!(failure(0x0c), Failure::SignIn));
    assert!(matches!(failure(0x0b), Failure::Premium));
    assert!(matches!(failure(0x02), Failure::Unavailable(_)));
}

#[test]
fn goes_on_to_the_next_access_point() {
    let (address, _) = access_point(|_| (packet::WELCOME, WELCOME.to_vec()), |_, _| Vec::new());
    let closed = TcpListener::bind("127.0.0.1:0")
        .unwrap()
        .local_addr()
        .unwrap();
    let points = [closed.to_string(), address];
    assert!(Link::open_trusting(&points, "token", "device", |_, _| true).is_ok());
}

#[test]
fn trusts_only_spotify() {
    let (address, _) = access_point(|_| unreachable!("nobody signs in"), |_, _| Vec::new());
    let Err(Failure::Unavailable(error)) = Link::open(&[address], "token", "device") else {
        panic!("signed in at a stranger");
    };
    assert_eq!(error, "the access point is not Spotify's");
}

#[test]
fn stops_waiting_when_cancelled_or_cut_off() {
    let (address, _) = access_point(
        |_| (packet::WELCOME, WELCOME.to_vec()),
        |_, _| vec![product("premium")],
    );
    let link = open(address).unwrap();
    let error = link.key(&[3; 16], &[7; 20], &|| Err("cancelled".into()));
    assert!(matches!(error, Err(Failure::Cancelled)));
    lock(&link.shared.out).0.shutdown(Shutdown::Both).unwrap();
    let error = link.key(&[3; 16], &[7; 20], &go);
    assert!(matches!(error, Err(Failure::Unavailable(_))));
    assert!(!link.is_open());
}
