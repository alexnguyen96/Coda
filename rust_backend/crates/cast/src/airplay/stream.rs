//! The audio of AirPlay: packets sent a little ahead of when they are to
//! be heard, the clock the receiver sets itself by, and what it asks to be
//! sent again. All of it goes over UDP.

use super::alac::FRAMES;
use super::sealed::Lock;
use bytes::Bytes;
use std::collections::VecDeque;
use std::net::SocketAddr;
use std::sync::{Arc, LazyLock, Mutex};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};
use tokio::net::UdpSocket;
use tokio::sync::{Notify, mpsc};
use tokio::time::{self, MissedTickBehavior};

pub(crate) const RATE: f64 = 44_100.0;
/// How far ahead of what is heard packets go out, in samples, which is what
/// Apple's own senders keep. Room for lost packets to be sent again.
const AHEAD: u32 = 77_175;
/// Receivers play this much later than the clock packets say.
const HARDWARE: u32 = 11_025;
/// From play to the first sound: time for the first packets to arrive.
const LEAD: Duration = Duration::from_millis(500);
/// Packets kept ready beyond those sent: ten seconds.
const READY_LIMIT: usize = 1_250;
/// Packets there have to be before a song starts: about half a second.
const PREFILL: usize = 64;
/// Packets kept to be sent again, more than are ever under way.
const KEPT: usize = 512;
/// The most packets sent at one tick, which spreads out a start.
const BURST: usize = 6;
const TICK: Duration = Duration::from_millis(5);
/// How often the receiver hears what the time is.
const SYNC: Duration = Duration::from_secs(1);

/// Seconds since 1900 with a binary fraction, off a clock that never jumps.
fn clock(at: Instant) -> u64 {
    static START: LazyLock<(Instant, Duration)> = LazyLock::new(|| {
        let since = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap_or_default();
        (Instant::now(), since + Duration::from_secs(2_208_988_800))
    });
    let (start, then) = *START;
    let time = then + at.saturating_duration_since(start);
    (time.as_secs() << 32) | ((u64::from(time.subsec_nanos()) << 32) / 1_000_000_000)
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum Event {
    /// There is enough to play.
    Ready,
    /// The song had nothing to play.
    Empty,
    /// The song has run dry for the moment.
    Starved,
    /// The last of the song has been heard.
    Finished,
}

/// Where the timestamps meet the clock: `time` is heard at `at`.
#[derive(Clone, Copy)]
struct Anchor {
    at: Instant,
    time: u32,
    /// The packet of the song that `time` begins.
    packet: u64,
}

struct State {
    /// Moves on with every song and seek, to tell events of the one before.
    turn: u64,
    sequence: u16,
    /// The timestamp of the next packet.
    time: u32,
    source: u32,
    /// Seals the audio of AirPlay 2.
    lock: Option<Lock>,
    /// Encoded and not sent.
    ready: VecDeque<Bytes>,
    /// Sent and perhaps not heard, in the order of the song.
    unheard: VecDeque<Bytes>,
    /// The number in the song of the first in `ready`.
    next: u64,
    kept: VecDeque<(u16, Bytes)>,
    anchor: Option<Anchor>,
    /// Nothing has gone out since the anchor was set.
    fresh: bool,
    synced: Option<Instant>,
    /// The whole song has been read.
    ended: bool,
    /// An event tells when there is enough to play.
    waiting: bool,
}

pub(crate) struct Stream {
    state: Mutex<State>,
    /// Room in `ready`.
    room: Notify,
    events: mpsc::UnboundedSender<(u64, Event)>,
}

impl Stream {
    /// With a `key` the audio is sealed.
    pub(crate) fn new(
        events: mpsc::UnboundedSender<(u64, Event)>,
        key: Option<&[u8; 32]>,
    ) -> Result<Arc<Self>, String> {
        let mut random = [0; 10];
        getrandom::fill(&mut random).map_err(|error| error.to_string())?;
        let word = |at: usize| u32::from_be_bytes(random[at..at + 4].try_into().expect("four"));
        Ok(Arc::new(Self {
            state: Mutex::new(State {
                turn: 0,
                sequence: u16::from_be_bytes([random[8], random[9]]),
                time: word(0),
                source: word(4),
                lock: key.map(Lock::new),
                ready: VecDeque::new(),
                unheard: VecDeque::new(),
                next: 0,
                kept: VecDeque::new(),
                anchor: None,
                fresh: false,
                synced: None,
                ended: false,
                waiting: false,
            }),
            room: Notify::new(),
            events,
        }))
    }

    fn state(&self) -> std::sync::MutexGuard<'_, State> {
        self.state.lock().expect("AirPlay stream")
    }

    fn tell(&self, state: &State, event: Event) {
        let _ = self.events.send((state.turn, event));
    }

    /// The sequence number and timestamp the next packet will have.
    pub(crate) fn mark(&self) -> (u16, u32) {
        let state = self.state();
        (state.sequence, state.time)
    }

    /// Forgets the song and gets ready for another, whose turn it returns.
    pub(crate) fn reset(&self) -> u64 {
        let mut state = self.state();
        state.turn += 1;
        state.ready.clear();
        state.unheard.clear();
        state.kept.clear();
        state.next = 0;
        state.anchor = None;
        state.ended = false;
        state.waiting = true;
        self.room.notify_waiters();
        state.turn
    }

    /// Takes the next packet of the song, waiting until there is room. False
    /// once the song is no longer wanted.
    pub(crate) async fn push(&self, turn: u64, packet: Bytes) -> bool {
        loop {
            let room = self.room.notified();
            tokio::pin!(room);
            room.as_mut().enable();
            {
                let mut state = self.state();
                if state.turn != turn {
                    return false;
                }
                if state.ready.len() < READY_LIMIT {
                    state.ready.push_back(packet);
                    if state.waiting && state.ready.len() >= PREFILL {
                        state.waiting = false;
                        self.tell(&state, Event::Ready);
                    }
                    return true;
                }
            }
            room.await;
        }
    }

    /// The song has been read to its end.
    pub(crate) fn end(&self, turn: u64) {
        let mut state = self.state();
        if state.turn != turn {
            return;
        }
        state.ended = true;
        if state.waiting {
            state.waiting = false;
            let empty = state.next == 0 && state.ready.is_empty();
            self.tell(&state, if empty { Event::Empty } else { Event::Ready });
        }
    }

    /// Starts or goes on. Returns the timestamp that is heard first.
    pub(crate) fn play(&self) -> u32 {
        let mut state = self.state();
        if state.anchor.is_none() {
            state.anchor = Some(Anchor {
                at: Instant::now() + LEAD,
                time: state.time,
                packet: state.next,
            });
            state.fresh = true;
        }
        state.anchor.map_or(state.time, |anchor| anchor.time)
    }

    /// Stops sending. What was sent and not heard is sent again later.
    pub(crate) fn pause(&self) {
        let mut state = self.state();
        let heard = heard(&state, Instant::now());
        state.anchor = None;
        // The packet being heard is started over.
        while !state.unheard.is_empty() && state.next - (state.unheard.len() as u64) < heard {
            state.unheard.pop_front();
        }
        while let Some(packet) = state.unheard.pop_back() {
            state.ready.push_front(packet);
            state.next -= 1;
        }
    }

    /// Seconds from where the song was begun to what is heard now.
    pub(crate) fn position(&self) -> f64 {
        let state = self.state();
        let now = Instant::now();
        match state.anchor {
            None => state.next as f64 * FRAMES as f64 / RATE,
            Some(anchor) => {
                let start = anchor.packet as f64 * FRAMES as f64 / RATE;
                let played = now.saturating_duration_since(anchor.at).as_secs_f64()
                    - f64::from(HARDWARE) / RATE;
                let sent = state.next as f64 * FRAMES as f64 / RATE;
                (start + played.max(0.0)).min(sent.max(start))
            }
        }
    }

    /// Sends what is due at `now`, and the time where that is due.
    fn due(&self, now: Instant) -> (Option<[u8; 20]>, Vec<Bytes>) {
        let mut state = self.state();
        let Some(anchor) = state.anchor else {
            return (None, Vec::new());
        };
        // Negative until the first sound.
        let played = if now >= anchor.at {
            (now - anchor.at).as_secs_f64() * RATE
        } else {
            -((anchor.at - now).as_secs_f64() * RATE)
        } as i64;
        let ahead = |state: &State| i64::from(state.time.wrapping_sub(anchor.time)) - played;
        if state.ready.is_empty() {
            let left = ahead(&state);
            if state.ended {
                if left <= -i64::from(HARDWARE) {
                    state.anchor = None;
                    state.unheard.clear();
                    self.tell(&state, Event::Finished);
                }
            } else if left <= 0 {
                // What comes now would be too late: begin anew once there
                // is enough.
                state.anchor = None;
                state.unheard.clear();
                state.waiting = true;
                self.tell(&state, Event::Starved);
                return (None, Vec::new());
            }
        }
        let mut clock_packet = None;
        if state.fresh || state.synced.is_none_or(|last| now - last >= SYNC) {
            let heard = anchor.time.wrapping_add(played as u32);
            clock_packet = Some(sync_packet(state.fresh, heard, now));
            state.synced = Some(now);
        }
        let mut packets = Vec::new();
        while packets.len() < BURST && ahead(&state) < i64::from(AHEAD) {
            let Some(payload) = state.ready.pop_front() else {
                break;
            };
            let packet = audio_packet(&mut state, &payload);
            state.fresh = false;
            let sequence = state.sequence;
            state.kept.push_back((sequence, packet.clone()));
            if state.kept.len() > KEPT {
                state.kept.pop_front();
            }
            state.unheard.push_back(payload);
            let limit = (AHEAD + HARDWARE) as usize / FRAMES + 2;
            if state.unheard.len() > limit {
                state.unheard.pop_front();
            }
            state.sequence = state.sequence.wrapping_add(1);
            state.time = state.time.wrapping_add(FRAMES as u32);
            state.next += 1;
            packets.push(packet);
        }
        if !packets.is_empty() {
            self.room.notify_waiters();
        }
        (clock_packet, packets)
    }

    /// The packets a receiver has missed, as many as are still here.
    fn again(&self, first: u16, count: u16) -> Vec<Bytes> {
        let state = self.state();
        let wanted = |sequence: u16| sequence.wrapping_sub(first) < count;
        state
            .kept
            .iter()
            .filter(|(sequence, _)| wanted(*sequence))
            .map(|(_, packet)| packet.clone())
            .collect()
    }
}

/// How many packets of the song have been heard in full.
fn heard(state: &State, now: Instant) -> u64 {
    let Some(anchor) = state.anchor else {
        return state.next;
    };
    let played = now.saturating_duration_since(anchor.at).as_secs_f64() * RATE;
    let played = (played - f64::from(HARDWARE)).max(0.0) as u64;
    (anchor.packet + played / FRAMES as u64).min(state.next)
}

fn audio_packet(state: &mut State, payload: &Bytes) -> Bytes {
    let mut packet = Vec::with_capacity(36 + payload.len());
    // The first after a break is marked.
    packet.extend([0x80, if state.fresh { 0xe0 } else { 0x60 }]);
    packet.extend(state.sequence.to_be_bytes());
    packet.extend(state.time.to_be_bytes());
    packet.extend(state.source.to_be_bytes());
    match &mut state.lock {
        // The seal is over the timestamp and source as well, and its number
        // follows it.
        Some(lock) => {
            let mut sealed = payload.to_vec();
            let number = lock.seal(&packet[4..12], &mut sealed);
            packet.extend(sealed);
            packet.extend(number);
        }
        None => packet.extend_from_slice(payload),
    }
    packet.into()
}

fn sync_packet(first: bool, heard: u32, now: Instant) -> [u8; 20] {
    let mut packet = [0; 20];
    packet[..4].copy_from_slice(&[if first { 0x90 } else { 0x80 }, 0xd4, 0, 7]);
    packet[4..8].copy_from_slice(&heard.to_be_bytes());
    packet[8..16].copy_from_slice(&clock(now).to_be_bytes());
    packet[16..].copy_from_slice(&heard.wrapping_add(AHEAD).to_be_bytes());
    packet
}

/// Answers a receiver that asks what time it is here.
fn timing_answer(request: &[u8], received: Instant) -> Option<[u8; 32]> {
    if request.len() < 32 || request[1] & 0x7f != 0x52 {
        return None;
    }
    let mut answer = [0; 32];
    answer[..4].copy_from_slice(&[0x80, 0xd3, request[2], request[3]]);
    answer[8..16].copy_from_slice(&request[24..32]);
    answer[16..24].copy_from_slice(&clock(received).to_be_bytes());
    answer[24..].copy_from_slice(&clock(Instant::now()).to_be_bytes());
    Some(answer)
}

/// Which packets a receiver asks for again.
fn missing(request: &[u8]) -> Option<(u16, u16)> {
    (request.len() >= 8 && request[1] & 0x7f == 0x55).then(|| {
        (
            u16::from_be_bytes([request[4], request[5]]),
            u16::from_be_bytes([request[6], request[7]]),
        )
    })
}

/// Tells the time on `socket` until it is dropped with its task.
pub(crate) async fn keep_time(socket: UdpSocket, receiver: std::net::IpAddr) {
    let mut request = [0; 64];
    loop {
        // A port that nobody listens at any more can fail a read.
        let Ok((length, from)) = socket.recv_from(&mut request).await else {
            time::sleep(TICK).await;
            continue;
        };
        if from.ip() != receiver {
            continue;
        }
        if let Some(answer) = timing_answer(&request[..length], Instant::now()) {
            let _ = socket.send_to(&answer, from).await;
        }
    }
}

/// Where a receiver takes the audio, and the clock that goes with it.
#[derive(Clone, Copy)]
pub(crate) struct Ports {
    pub(crate) audio: SocketAddr,
    pub(crate) control: SocketAddr,
}

/// Sends the stream to `ports` until it is dropped with its task.
pub(crate) async fn send(stream: Arc<Stream>, audio: UdpSocket, control: UdpSocket, ports: Ports) {
    let sending = async {
        let mut ticks = time::interval(TICK);
        ticks.set_missed_tick_behavior(MissedTickBehavior::Skip);
        loop {
            ticks.tick().await;
            let (clock, packets) = stream.due(Instant::now());
            if let Some(clock) = clock {
                let _ = control.send_to(&clock, ports.control).await;
            }
            for packet in packets {
                let _ = audio.send_to(&packet, ports.audio).await;
            }
        }
    };
    let answering = async {
        let mut request = [0; 64];
        loop {
            let Ok((length, from)) = control.recv_from(&mut request).await else {
                time::sleep(TICK).await;
                continue;
            };
            if from.ip() != ports.control.ip() {
                continue;
            }
            let Some((first, count)) = missing(&request[..length]) else {
                continue;
            };
            for packet in stream.again(first, count) {
                let mut answer = vec![0x80, 0xd6, 0, 1];
                answer.extend_from_slice(&packet);
                let _ = control.send_to(&answer, from).await;
            }
        }
    };
    tokio::join!(sending, answering);
}

#[cfg(test)]
mod tests {
    use super::*;

    fn filled(packets: usize) -> (Arc<Stream>, mpsc::UnboundedReceiver<(u64, Event)>, u64) {
        let (sender, events) = mpsc::unbounded_channel();
        let stream = Stream::new(sender, None).unwrap();
        let turn = stream.reset();
        for number in 0..packets {
            let packet = Bytes::from((number as u32).to_be_bytes().to_vec());
            stream.state().ready.push_back(packet);
        }
        (stream, events, turn)
    }

    fn number(packet: &Bytes) -> u32 {
        u32::from_be_bytes(packet[12..16].try_into().unwrap())
    }

    /// Everything sent until `until` after the start.
    fn run(stream: &Stream, from: Instant, until: Duration) -> (Vec<Bytes>, Vec<[u8; 20]>) {
        let (mut packets, mut clocks) = (Vec::new(), Vec::new());
        let mut at = Duration::ZERO;
        while at <= until {
            let (clock, sent) = stream.due(from + at);
            clocks.extend(clock);
            packets.extend(sent);
            at += TICK;
        }
        (packets, clocks)
    }

    #[test]
    fn packets_go_out_as_far_ahead_as_was_said_and_no_further() {
        let (stream, _events, _) = filled(2_000);
        let first = stream.play();
        let start = Instant::now();
        let (packets, clocks) = run(&stream, start, Duration::from_secs(3));
        // Heard so far: three seconds less the lead. On top, what is ahead.
        let expected = (2.5 * RATE + f64::from(AHEAD)) / FRAMES as f64;
        assert!((packets.len() as f64 - expected).abs() < 4.0);
        assert_eq!(packets[0][1], 0xe0);
        assert_eq!(packets[1][1], 0x60);
        assert_eq!(packets[0][4..8], first.to_be_bytes());
        for (index, packet) in packets.iter().enumerate() {
            assert_eq!(number(packet), index as u32);
        }
        // One at the start and one each second.
        assert_eq!(clocks.len(), 4);
        assert_eq!(clocks[0][..4], [0x90, 0xd4, 0, 7]);
        assert_eq!(clocks[1][..4], [0x80, 0xd4, 0, 7]);
        let field =
            |clock: &[u8; 20], at: usize| u32::from_be_bytes(clock[at..at + 4].try_into().unwrap());
        assert_eq!(
            field(&clocks[1], 16).wrapping_sub(field(&clocks[1], 4)),
            AHEAD
        );
        // A second between two clocks is a second of samples.
        let step = field(&clocks[2], 4).wrapping_sub(field(&clocks[1], 4));
        assert!(step.abs_diff(44_100) <= 1, "{step}");
        let seconds = field(&clocks[2], 8) - field(&clocks[1], 8);
        assert_eq!(seconds, 1);
    }

    #[test]
    fn a_pause_sends_again_what_was_not_heard() {
        let (stream, _events, _) = filled(2_000);
        stream.play();
        // As if the song had played for two seconds.
        let now = Instant::now();
        stream.state().anchor.as_mut().unwrap().at = now - Duration::from_secs(2);
        let shortly = Duration::from_millis(500);
        run(&stream, now - shortly, shortly);
        let before = stream.position();
        assert!((before - 1.75).abs() < 0.1, "{before}");
        let (sequence, time) = stream.mark();
        stream.pause();
        let paused = stream.position();
        assert!((paused - before).abs() < 0.02, "{paused} {before}");
        stream.play();
        let (packets, _) = run(&stream, Instant::now(), Duration::from_millis(20));
        let first = f64::from(number(&packets[0])) * FRAMES as f64 / RATE;
        assert!((first - paused).abs() < 0.02, "{first} {paused}");
        // The receiver hears of nothing twice: the numbers go on.
        assert_eq!(packets[0][2..4], sequence.to_be_bytes());
        assert_eq!(packets[0][4..8], time.to_be_bytes());
        for pair in packets.windows(2) {
            assert_eq!(number(&pair[1]), number(&pair[0]) + 1);
        }
    }

    #[test]
    fn the_end_is_told_once_it_was_heard() {
        let (stream, mut events, turn) = filled(100);
        stream.end(turn);
        assert_eq!(events.try_recv().unwrap(), (turn, Event::Ready));
        stream.play();
        let start = Instant::now();
        let length = Duration::from_secs_f64(100.0 * FRAMES as f64 / RATE);
        run(&stream, start, LEAD + length);
        assert!(events.try_recv().is_err());
        run(&stream, start + LEAD + length, Duration::from_millis(300));
        assert_eq!(events.try_recv().unwrap(), (turn, Event::Finished));
        assert!(events.try_recv().is_err());
    }

    #[tokio::test]
    async fn a_song_that_runs_dry_waits_for_more() {
        let (stream, mut events, turn) = filled(80);
        stream.state().waiting = false;
        stream.play();
        run(&stream, Instant::now(), Duration::from_secs(3));
        assert_eq!(events.try_recv().unwrap(), (turn, Event::Starved));
        for _ in 0..PREFILL {
            assert!(stream.push(turn, Bytes::from_static(&[0; 4])).await);
        }
        assert_eq!(events.try_recv().unwrap(), (turn, Event::Ready));
        // A song that was replaced has no more to say.
        stream.reset();
        assert!(!stream.push(turn, Bytes::from_static(&[0; 4])).await);
        stream.end(turn);
        assert!(events.try_recv().is_err());
    }

    #[test]
    fn a_song_of_nothing_is_told() {
        let (stream, mut events, turn) = filled(0);
        stream.end(turn);
        assert_eq!(events.try_recv().unwrap(), (turn, Event::Empty));
    }

    #[test]
    fn a_receiver_gets_what_it_missed_and_the_time() {
        let (stream, _events, _) = filled(200);
        stream.state().sequence = u16::MAX - 1;
        stream.play();
        run(&stream, Instant::now(), Duration::from_millis(100));
        let request = [0x80, 0xd5, 0, 1, 0xff, 0xff, 0, 3];
        let (first, count) = missing(&request).unwrap();
        let again = stream.again(first, count);
        assert_eq!(again.iter().map(number).collect::<Vec<_>>(), [1, 2, 3]);

        let mut ask = [0; 32];
        ask[..4].copy_from_slice(&[0x80, 0xd2, 0, 7]);
        ask[24..].copy_from_slice(&7_u64.to_be_bytes());
        let answer = timing_answer(&ask, Instant::now()).unwrap();
        assert_eq!(answer[..4], [0x80, 0xd3, 0, 7]);
        assert_eq!(answer[8..16], 7_u64.to_be_bytes());
        assert!(answer[16..24] <= answer[24..]);
        assert!(timing_answer(&ask[..16], Instant::now()).is_none());
        assert!(missing(&ask).is_none());
    }
}
