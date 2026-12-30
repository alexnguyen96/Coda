//! Asking several at once: the next sources while the one whose turn it is
//! takes its time, and the servers that one extension can ask side by side.

use crate::manager::StreamFailure;
use mornye_core::cancellation::{CancellationDomain, CancellationRegistry, RequestLease};
use serde_json::Value;
use std::collections::BTreeMap;
use std::sync::mpsc::{Receiver, RecvTimeoutError, Sender, channel};
use std::sync::{Arc, Mutex};
use std::thread::{Builder, Scope};
use std::time::{Duration, Instant};

/// How often a wait looks whether the listener has moved on.
const POLL: Duration = Duration::from_millis(20);
/// How long a source has for itself before the next one looks as well.
const HEAD_START: Duration = Duration::from_millis(600);
/// How long a source may keep a song waiting that another could play.
const PATIENCE: Duration = Duration::from_millis(2_500);
/// How many sources look ahead of their turn.
const AHEAD: usize = 2;

/// Work of its own that stops when this is dropped.
struct Errand {
    lease: Arc<RequestLease>,
    _registry: CancellationRegistry,
}

impl Errand {
    fn new() -> Self {
        let registry = CancellationRegistry::new(CancellationDomain::ExtensionRequest);
        let lease = registry.acquire("").expect("new cancellation lease");
        Self {
            lease: Arc::new(lease),
            _registry: registry,
        }
    }
}

/// Asks through every lane at once and takes the first answer that is `good`;
/// the others stop. Without one, the first lane's answer counts.
pub(super) fn first_lane<T: Send>(
    lanes: &[String],
    lease: &Arc<RequestLease>,
    ask: impl Fn(&str, &Arc<RequestLease>) -> T + Sync,
    good: impl Fn(&T) -> bool,
) -> T {
    let Some((first, others)) = lanes.split_first() else {
        return ask("", lease);
    };
    let mut errands: Vec<_> = others.iter().map(|lane| (lane, Errand::new())).collect();
    let own = Errand::new();
    std::thread::scope(|scope| {
        let (told, answers) = channel();
        for (index, (lane, errand)) in std::iter::once((first, &own))
            .chain(errands.iter().map(|(lane, errand)| (*lane, errand)))
            .enumerate()
        {
            let (told, ask, lease) = (told.clone(), &ask, Arc::clone(&errand.lease));
            let _ = Builder::new()
                .name("source-lane".into())
                .spawn_scoped(scope, move || {
                    let _ = told.send((index, ask(lane, &lease)));
                });
        }
        drop(told);
        let mut kept = BTreeMap::new();
        loop {
            let stopped = lease.check_active().is_err();
            match answers.recv_timeout(POLL) {
                Ok((_, answer)) if good(&answer) => {
                    own.lease.release();
                    errands.drain(..).for_each(drop);
                    return answer;
                }
                Ok((index, answer)) => {
                    kept.insert(index, answer);
                }
                Err(RecvTimeoutError::Timeout) if stopped => {
                    own.lease.release();
                    errands.drain(..).for_each(drop);
                }
                Err(RecvTimeoutError::Timeout) => {}
                // No thread to be had: ask the plain way.
                Err(RecvTimeoutError::Disconnected) => {
                    return kept
                        .pop_first()
                        .map_or_else(|| ask(first, lease), |(_, answer)| answer);
                }
            }
        }
    })
}

/// What a source said about a song.
pub(super) struct Told {
    pub availability: Result<Value, String>,
    pub quality: String,
    /// The audio, once the source had the song.
    pub stream: Option<Result<Value, StreamFailure>>,
}

impl Told {
    pub fn refused(availability: Result<Value, String>) -> Self {
        Self {
            availability,
            quality: String::new(),
            stream: None,
        }
    }

    pub fn plays(&self) -> bool {
        matches!(self.stream, Some(Ok(_)))
    }
}

/// The sources that look for a song, each in a thread of its own.
pub(super) struct Scouts<'scope, 'env> {
    scope: &'scope Scope<'scope, 'env>,
    out: BTreeMap<String, (Instant, Errand)>,
    back: BTreeMap<String, Told>,
    told: Sender<(String, Told)>,
    answers: Receiver<(String, Told)>,
}

impl<'scope, 'env> Scouts<'scope, 'env> {
    pub fn new(scope: &'scope Scope<'scope, 'env>) -> Self {
        let (told, answers) = channel();
        Self {
            scope,
            out: BTreeMap::new(),
            back: BTreeMap::new(),
            told,
            answers,
        }
    }

    fn send<F>(&mut self, id: &str, ask: F)
    where
        F: FnOnce(&Arc<RequestLease>) -> Told + Send + 'scope,
    {
        if self.out.contains_key(id) {
            return;
        }
        let errand = Errand::new();
        let (told, name, lease) = (self.told.clone(), id.to_owned(), Arc::clone(&errand.lease));
        let sent = Builder::new()
            .name("source-scout".into())
            .spawn_scoped(self.scope, move || {
                let answer = ask(&lease);
                let _ = told.send((name, answer));
            });
        if let Err(error) = sent {
            self.back
                .insert(id.to_owned(), Told::refused(Err(error.to_string())));
        }
        self.out.insert(id.to_owned(), (Instant::now(), errand));
    }

    /// Waits for `id`, whose turn it is, while the ones after it begin to
    /// look. Nothing when it let another one that `may_pass` go first.
    pub fn wait<F>(
        &mut self,
        id: &str,
        next: &[String],
        may_pass: bool,
        lease: &RequestLease,
        mut ask: impl FnMut(&str) -> F,
    ) -> Result<Option<Told>, String>
    where
        F: FnOnce(&Arc<RequestLease>) -> Told + Send + 'scope,
    {
        self.send(id, ask(id));
        let begun = self.out[id].0;
        let mut waiting = next.iter().take(AHEAD);
        let mut due = Instant::now() + HEAD_START;
        loop {
            if let Some(told) = self.back.remove(id) {
                return Ok(Some(told));
            }
            lease.check_active().map_err(|error| error.to_string())?;
            if Instant::now() >= due {
                due += HEAD_START;
                if let Some(next) = waiting.next() {
                    self.send(next, ask(next));
                }
            }
            if may_pass
                && begun.elapsed() >= PATIENCE
                && next
                    .iter()
                    .any(|id| self.back.get(id).is_some_and(Told::plays))
            {
                // What it is doing ends here.
                if let Some((_, errand)) = self.out.get(id) {
                    errand.lease.release();
                }
                return Ok(None);
            }
            if let Ok((id, told)) = self.answers.recv_timeout(POLL) {
                self.back.insert(id, told);
            }
        }
    }
}

/// The sources that asked to be left alone for a while, or that cannot be
/// reached. They are asked after the others until their time is up.
#[derive(Default)]
pub(crate) struct Rests(Mutex<BTreeMap<String, Rest>>);

#[derive(Default)]
struct Rest {
    until: Option<Instant>,
    /// How often in a row it could not be reached.
    unreachable: u32,
    reason: &'static str,
}

impl Rests {
    const SHORTEST: u64 = 30;
    const LONGEST: u64 = 15 * 60;
    /// One lost connection says nothing about the source.
    const PATIENT: u32 = 3;

    pub fn note(&self, id: &str, kind: &str, retry_after_seconds: i64) {
        let mut rests = self.0.lock().expect("resting sources lock");
        let rest = rests.entry(id.to_owned()).or_default();
        let seconds = match kind {
            "rate_limit" | "rate_limited" | "server_busy" => {
                rest.reason = "it had too many requests";
                u64::try_from(retry_after_seconds)
                    .ok()
                    .filter(|seconds| *seconds > 0)
                    .unwrap_or(60)
            }
            "network" | "timeout" => {
                rest.unreachable = rest.unreachable.saturating_add(1);
                rest.reason = "it could not be reached";
                let Some(more) = rest.unreachable.checked_sub(Self::PATIENT) else {
                    return;
                };
                Self::SHORTEST << more.min(5)
            }
            _ => {
                rests.remove(id);
                return;
            }
        };
        let seconds = seconds.clamp(Self::SHORTEST, Self::LONGEST);
        rest.until = Some(Instant::now() + Duration::from_secs(seconds));
    }

    /// Why `id` rests now.
    pub fn reason(&self, id: &str) -> Option<&'static str> {
        let rests = self.0.lock().expect("resting sources lock");
        let rest = rests.get(id)?;
        (rest.until? > Instant::now()).then_some(rest.reason)
    }

    /// The resting sources after the others.
    pub fn last(&self, priority: &mut [String]) {
        priority.sort_by_key(|id| self.reason(id).is_some());
    }
}

#[cfg(test)]
#[path = "race_tests.rs"]
mod tests;
