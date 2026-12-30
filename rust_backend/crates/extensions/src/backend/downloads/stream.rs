//! Finds the address a song plays from, without saving a file. Provider
//! order, fallback and refusals are those of downloads. Extension code runs
//! in worker VMs, so a search in the same extension does not delay a tap.

use super::dash;
use super::matching::matches_track;
use super::metadata::{apply_metadata, host_track, preferred_track_id};
use super::planner::{Outcome, Plan, ProviderTask};
use super::race::{Scouts, Told, first_lane};
use super::result::failure;
use super::{availability_input, enrich_input};
use crate::backend::Backend;
use crate::download::native_error_response;
use crate::manager::{ManagerError, ProviderKind, StreamFailure, Worker};
use crate::manifest::ExtensionManifest;
use base64::{Engine, engine::general_purpose::STANDARD};
use mornye_core::cancellation::RequestLease;
use mornye_core::downloads::DownloadRequest;
use mornye_core::matching::lowercase;
use mornye_core::metadata::reenrich::text;
use serde_json::{Map, Value, json};
use std::collections::{BTreeMap, BTreeSet};
use std::sync::Arc;
use std::time::{Duration, Instant};

const MAX_HEADERS: usize = 20;
/// Completing the song only improves the match, and the listener is waiting.
const ENRICH_TIMEOUT_MS: u64 = 5_000;
/// Too little time left to ask the source whether others may stand in.
const SHORTEST_QUESTION: Duration = Duration::from_millis(500);

/// The time one provider has left, and the VM that answers for it.
struct Turn<'a> {
    worker: Worker<'a>,
    deadline: Instant,
}

impl Turn<'_> {
    fn left_ms(&self) -> u64 {
        (self.deadline.saturating_duration_since(Instant::now())).as_millis() as u64
    }

    fn verified(
        &self,
        manifest: &ExtensionManifest,
        lease: &Arc<RequestLease>,
    ) -> Result<(), String> {
        if self
            .worker
            .needs_verification(self.left_ms(), lease)
            .map_err(|error| error.to_string())?
        {
            return Err(format!(
                "verification_required: extension '{}' needs signed-session verification",
                manifest.name
            ));
        }
        Ok(())
    }

    /// The checked address of the song `request.provider_track_id`.
    fn resolve(
        &mut self,
        manifest: &ExtensionManifest,
        request: &DownloadRequest,
        availability: &Value,
        (quality, lane): (&str, &str),
        direct: bool,
        lease: &Arc<RequestLease>,
    ) -> Result<Value, StreamFailure> {
        let mut options = stream_options(request, availability, self.left_ms());
        if !lane.is_empty() {
            options["lane"] = lane.into();
        }
        let answer = self.worker.resolve_stream(
            &request.provider_track_id,
            quality,
            &options,
            self.left_ms(),
            lease,
        )?;
        let stream = checked_stream(&answer, &|url| self.worker.check_url(url))
            .map_err(|error| StreamFailure::new("extension_error", error))?;
        if direct || same_song(request, manifest, &stream, availability) {
            Ok(stream)
        } else {
            Err(StreamFailure::new(
                "not_found",
                format!("provider {} returned a different track", manifest.name),
            ))
        }
    }
}

struct StreamTask<'scope, 'env> {
    backend: &'env Backend,
    lease: Arc<RequestLease>,
    scouts: Scouts<'scope, 'env>,
    /// Whom the plan asks after the source whose turn it is, and whether they
    /// may go first when that one takes long.
    next: Vec<String>,
    may_pass: bool,
    told: Option<Told>,
    turn: Option<Turn<'env>>,
    enriched: bool,
    /// When the source's direct turn ends, once it has failed.
    source_deadline: Option<Instant>,
    source_answer: Option<Result<Value, String>>,
    /// Failures by provider and track id, which asking again would repeat.
    failed: BTreeMap<(String, String), Value>,
    attempts: Vec<Value>,
}

impl Backend {
    /// The reply is JSON for every outcome, including a cancelled request.
    /// Only a closed backend is an error.
    pub fn resolve_stream_by_strategy_json(
        &self,
        raw: &str,
        lease: Option<Arc<RequestLease>>,
    ) -> Result<String, String> {
        let _operation = self.enter()?;
        let mut request = match DownloadRequest::parse(raw) {
            Ok(request) => request,
            Err(error) => {
                return Ok(refusal(
                    &native_error_response(&format!("Invalid request: {error}")),
                    &[],
                )
                .to_string());
            }
        };
        request.normalize();
        request.source = request.source.trim().to_owned();
        // These name a queued download, whose progress and cancellation a
        // stream of the same song must not touch.
        request.item_id.clear();
        request.download_action.clear();
        let check = || {
            self.check()?;
            lease.as_ref().map_or(Ok(()), |lease| {
                lease.check_active().map_err(|error| error.to_string())
            })
        };
        let reply = check().and_then(|()| {
            self.metadata_provider_work_result(&check, |lease| {
                self.plan_stream(request, lease).map_err(ManagerError)
            })
            .map_err(|error| error.to_string())
        });
        Ok(reply
            .unwrap_or_else(|error| refusal(&native_error_response(&error), &[]))
            .to_string())
    }

    fn plan_stream(
        &self,
        request: DownloadRequest,
        lease: Arc<RequestLease>,
    ) -> Result<Value, String> {
        let streams = |id: &str| {
            self.download_manifest(id)
                .ok()
                .filter(|manifest| ProviderKind::Stream.offered_by(manifest))
        };
        if self
            .enabled_ids(|manifest| ProviderKind::Stream.offered_by(manifest))
            .map_err(|error| error.to_string())?
            .is_empty()
        {
            return Ok(refusal(
                &failure(
                    "",
                    "No enabled extension can stream songs",
                    "no_stream_provider",
                    0,
                ),
                &[],
            ));
        }
        let mut selected = request.service.trim().to_owned();
        if self.download_manifest(&selected).is_ok() && streams(&selected).is_none() {
            // The chosen download service says nothing about streaming.
            selected.clear();
        }
        let source = streams(&request.source)
            .filter(|_| request.use_fallback || selected.is_empty() || selected == request.source);
        if !request.use_fallback && source.is_some() {
            selected.clone_from(&request.source);
        }
        let direct = source.is_some_and(|manifest| !own_track_id(&request, &manifest).is_empty());
        let mut priority = self
            .provider_order(ProviderKind::Stream, &selected, request.use_fallback)
            .map_err(|error| error.to_string())?;
        self.stream_rests.last(&mut priority);
        let resting: Vec<_> = priority
            .iter()
            .filter_map(|id| Some((id.clone(), self.stream_rests.reason(id)?)))
            .collect();
        let (reply, mut attempts) = std::thread::scope(|scope| {
            let mut task = StreamTask {
                backend: self,
                lease: Arc::clone(&lease),
                scouts: Scouts::new(scope),
                next: Vec::new(),
                may_pass: false,
                told: None,
                turn: None,
                enriched: false,
                source_deadline: None,
                source_answer: None,
                failed: BTreeMap::new(),
                attempts: Vec::new(),
            };
            let reply = self.run_plan(
                Plan {
                    request,
                    selected,
                    priority,
                    direct,
                },
                &mut task,
                &lease,
            );
            (reply, task.attempts)
        });
        let mut reply = reply?;
        if reply["success"] != true {
            return Ok(refusal(&reply, &attempts));
        }
        for (id, reason) in resting {
            if reply["provider"] != id && !attempts.iter().any(|attempt| attempt["provider"] == id)
            {
                attempts.push(json!({"provider":id,"reason":format!("Not asked: {reason}")}));
            }
        }
        reply["attempts"] = attempts.into();
        Ok(reply)
    }

    /// Everything one source is asked about a song it may have.
    fn ask_stream(
        &self,
        manifest: &ExtensionManifest,
        request: &DownloadRequest,
        lease: &Arc<RequestLease>,
    ) -> Told {
        first_lane(
            &manifest.lanes(),
            lease,
            |lane, lease| {
                self.ask_stream_lane(manifest, request, lane, lease)
                    .unwrap_or_else(|error| Told::refused(Err(error)))
            },
            Told::plays,
        )
    }

    fn ask_stream_lane(
        &self,
        manifest: &ExtensionManifest,
        request: &DownloadRequest,
        lane: &str,
        lease: &Arc<RequestLease>,
    ) -> Result<Told, String> {
        let deadline = Instant::now() + Duration::from_millis(manifest.stream_timeout_ms());
        let mut turn = self.stream_turn(manifest, deadline, lease)?;
        turn.verified(manifest, lease)?;
        let mut input = availability_input(manifest, request);
        input.lane = lane.to_owned();
        let availability = turn
            .worker
            .availability(input, turn.left_ms(), lease)
            .map_err(|error| error.to_string())?;
        if availability["available"] != true {
            return Ok(Told::refused(Ok(availability)));
        }
        let mut wanted = request.clone();
        wanted.download_provider.clone_from(&manifest.name);
        wanted.provider_track_id = text(&availability, "track_id").to_owned();
        let quality = self.stream_quality(manifest, request);
        let stream = turn.resolve(
            manifest,
            &wanted,
            &availability,
            (&quality, lane),
            false,
            lease,
        );
        Ok(Told {
            availability: Ok(availability),
            quality,
            stream: Some(stream),
        })
    }

    fn stream_turn(
        &self,
        manifest: &ExtensionManifest,
        deadline: Instant,
        lease: &Arc<RequestLease>,
    ) -> Result<Turn<'_>, String> {
        self.worker(&manifest.name, lease)
            .map(|worker| Turn { worker, deadline })
            .map_err(|error| error.to_string())
    }

    fn stream_quality(&self, manifest: &ExtensionManifest, request: &DownloadRequest) -> String {
        manifest.resolve_stream_quality(&request.quality, self.quality_source(request).as_ref())
    }
}

impl<'env> StreamTask<'_, 'env> {
    fn begin(&mut self, manifest: &ExtensionManifest) -> Result<&mut Turn<'env>, String> {
        let deadline = Instant::now() + Duration::from_millis(manifest.stream_timeout_ms());
        self.begin_until(manifest, deadline)
    }

    fn begin_until(
        &mut self,
        manifest: &ExtensionManifest,
        deadline: Instant,
    ) -> Result<&mut Turn<'env>, String> {
        self.turn = None;
        let turn = self.backend.stream_turn(manifest, deadline, &self.lease)?;
        Ok(self.turn.insert(turn))
    }

    /// Asks a source that is not the song's own, while the next ones look
    /// ahead of their turn.
    fn race(
        &mut self,
        request: &DownloadRequest,
        manifest: &ExtensionManifest,
    ) -> Result<Value, String> {
        let backend = self.backend;
        let told = self.scouts.wait(
            &manifest.name,
            &self.next,
            self.may_pass,
            &self.lease,
            |id| {
                let (id, request) = (id.to_owned(), request.clone());
                move |lease: &Arc<RequestLease>| match backend.download_manifest(&id) {
                    Ok(manifest) => backend.ask_stream(&manifest, &request, lease),
                    Err(error) => Told::refused(Err(error.to_string())),
                }
            },
        )?;
        let Some(told) = told else {
            return Err("timeout: another source was ready first".into());
        };
        let availability = told.availability.clone();
        self.told = Some(told);
        availability
    }

    /// The source knows its song better than the app does. Only an ISRC is
    /// worth asking for before other providers search.
    fn enrich(&mut self, request: &mut DownloadRequest) {
        if std::mem::replace(&mut self.enriched, true)
            || !request.isrc.trim().is_empty()
            || !self
                .backend
                .download_manifest(&request.source)
                .is_ok_and(|manifest| manifest.has_type("metadata_provider"))
        {
            return;
        }
        let track = self
            .backend
            .worker(&request.source, &self.lease)
            .and_then(|mut worker| {
                worker.enrich_track(
                    &enrich_input(request).to_string(),
                    ENRICH_TIMEOUT_MS,
                    &self.lease,
                )
            });
        if let Ok(track) = track {
            apply_metadata(request, &track, true);
        }
    }
}

impl ProviderTask for StreamTask<'_, '_> {
    const KIND: ProviderKind = ProviderKind::Stream;
    const FAILED: &'static str = "Stream failed";
    const NO_PROVIDER: &'static str = "No extension could be asked for this song";

    fn availability(
        &mut self,
        request: &mut DownloadRequest,
        manifest: &ExtensionManifest,
        direct: bool,
    ) -> Result<Value, String> {
        let id = &manifest.name;
        if *id != request.source {
            self.enrich(request);
        }
        self.told = None;
        if *id != request.source {
            return self.race(request, manifest);
        }
        let lease = Arc::clone(&self.lease);
        let turn = self.begin(manifest)?;
        turn.verified(manifest, &lease)?;
        if direct {
            return Ok(json!({"available":true,"track_id":own_track_id(request, manifest)}));
        }
        if let Some(answer) = self.source_answer.take() {
            return answer;
        }
        let turn = self.turn.as_mut().expect("the provider's turn");
        turn.worker
            .availability(
                availability_input(manifest, request),
                turn.left_ms(),
                &lease,
            )
            .map_err(|error| error.to_string())
    }

    fn attempt(
        &mut self,
        request: &DownloadRequest,
        manifest: &ExtensionManifest,
        availability: &Value,
        direct: bool,
    ) -> Result<Outcome, String> {
        let id = &manifest.name;
        let key = (id.clone(), request.provider_track_id.clone());
        let (quality, stream, deadline) = if let Some(told) = self.told.take() {
            let stream = told.stream.expect("a source that has the song");
            (told.quality, stream, None)
        } else {
            let mut turn = self.turn.take().expect("the provider's turn");
            if let Some(response) = self.failed.get(&key) {
                return Ok(Outcome::Retry(response.clone()));
            }
            let (backend, deadline) = (self.backend, turn.deadline);
            let quality = backend.stream_quality(manifest, request);
            let lanes = manifest.lanes();
            let stream = if lanes.is_empty() {
                let how = (quality.as_str(), "");
                turn.resolve(manifest, request, availability, how, direct, &self.lease)
            } else {
                drop(turn);
                first_lane(
                    &lanes,
                    &self.lease,
                    |lane, lease| {
                        let how = (quality.as_str(), lane);
                        backend
                            .stream_turn(manifest, deadline, lease)
                            .map_err(|error| StreamFailure::new("provider_unavailable", error))?
                            .resolve(manifest, request, availability, how, direct, lease)
                    },
                    Result::is_ok,
                )
            };
            (quality, stream, Some(deadline))
        };
        let name = match manifest.display_name.trim() {
            "" => id.as_str(),
            name => name,
        };
        Ok(match stream {
            Ok(stream) => {
                self.backend.stream_rests.note(id, "", 0);
                Outcome::Final(json!({
                    "success":true,
                    "provider":id,
                    "provider_name":name,
                    "track_id":request.provider_track_id,
                    "quality":quality,
                    "stream":stream,
                }))
            }
            Err(error) => {
                if direct {
                    self.source_deadline = deadline;
                }
                let response = failure(id, &error.message, &error.kind, 0);
                self.failed.insert(key, response.clone());
                Outcome::Retry(response)
            }
        })
    }

    /// Downloads ask the source first whether its recording may be replaced.
    /// A stream asks only after the source could not play it itself.
    fn before_fallback(
        &mut self,
        request: &DownloadRequest,
        selected: &mut String,
        priority: &mut Vec<String>,
    ) -> Result<(), String> {
        self.turn = None;
        let Some(deadline) = self.source_deadline.take() else {
            return Ok(());
        };
        if *selected == request.source
            || priority.iter().all(|id| *id == request.source)
            || deadline.saturating_duration_since(Instant::now()) < SHORTEST_QUESTION
        {
            return Ok(());
        }
        let Ok(manifest) = self.backend.download_manifest(&request.source) else {
            return Ok(());
        };
        let lease = Arc::clone(&self.lease);
        let answer = self.begin_until(&manifest, deadline).and_then(|turn| {
            turn.worker
                .availability(
                    availability_input(&manifest, request),
                    turn.left_ms(),
                    &lease,
                )
                .map_err(|error| error.to_string())
        });
        self.turn = None;
        if let Ok(answer) = &answer
            && answer["skip_fallback"] == true
        {
            selected.clone_from(&request.source);
            *priority = vec![request.source.clone()];
        }
        self.source_answer = Some(answer);
        Ok(())
    }

    fn upcoming(&mut self, may_pass: bool, next: Vec<String>) {
        self.may_pass = may_pass;
        self.next = next;
    }

    fn refused(&mut self, id: &str, response: &Value) {
        self.backend.stream_rests.note(
            id,
            text(response, "error_type"),
            response["retry_after_seconds"].as_i64().unwrap_or_default(),
        );
        let attempt = json!({"provider":id,"reason":text(response, "error")});
        if !self.attempts.contains(&attempt) {
            self.backend.log_provider_failure(
                "StreamPlanner",
                id,
                "stream",
                text(response, "error"),
            );
            self.attempts.push(attempt);
        }
    }
}

/// The id by which the source itself knows the song; empty when the request
/// only has ids of other services.
fn own_track_id(request: &DownloadRequest, manifest: &ExtensionManifest) -> String {
    if !request.spotify_id.trim().is_empty()
        || manifest
            .capabilities
            .contains_key("replacesBuiltInProviders")
    {
        let id = preferred_track_id(request, manifest, "");
        if !id.is_empty() {
            return id;
        }
    }
    let service = request.service.trim();
    if service.is_empty() || service == request.source {
        request.provider_track_id.trim().to_owned()
    } else {
        String::new()
    }
}

fn stream_options(request: &DownloadRequest, availability: &Value, left_ms: u64) -> Value {
    let mut prepared = availability["prepared_context"]
        .as_object()
        .cloned()
        .unwrap_or_default();
    prepared.insert("host_track".into(), host_track(request));
    let mut options = json!({"resolutionTimeoutMs":left_ms,"preparedContext":prepared});
    if request.stream_force_refresh {
        options["forceRefresh"] = true.into();
    }
    let containers: Vec<_> = request
        .stream_containers
        .iter()
        .flatten()
        .map(|container| lowercase(container.trim()))
        .filter(|container| !container.is_empty())
        .collect();
    if !containers.is_empty() {
        options["containers"] = containers.into();
    }
    options
}

/// The wrong-song check of downloads. An answer that does not say which song
/// it is stands for the one that `checkAvailability` described.
fn same_song(
    request: &DownloadRequest,
    manifest: &ExtensionManifest,
    stream: &Value,
    availability: &Value,
) -> bool {
    let trusted = manifest.name == request.source
        || manifest
            .track_matching
            .as_ref()
            .is_some_and(|matching| matching.custom_matching);
    let mut found = stream.clone();
    if text(&found, "title").is_empty() && text(&found, "artist").is_empty() {
        for key in ["title", "artist", "album", "isrc"] {
            if text(&found, key).is_empty() {
                found[key] = text(availability, key).trim().into();
            }
        }
        if found["duration_ms"].as_i64().unwrap_or_default() <= 0 {
            found["duration_ms"] = availability["duration_ms"].clone();
        }
    }
    let both = |wanted: &str, key: &str| !wanted.trim().is_empty() && !text(&found, key).is_empty();
    let comparable = both(&request.track_name, "title")
        || both(&request.artist_name, "artist")
        || (both(&request.isrc, "isrc")
            && request
                .isrc
                .trim()
                .eq_ignore_ascii_case(text(&found, "isrc")));
    (trusted || comparable) && matches_track(request, &found, trusted)
}

/// Keeps the documented fields of an answer whose address and headers are
/// safe to hand to the player.
pub(super) fn checked_stream(
    answer: &Value,
    check_url: &dyn Fn(&str) -> Result<(), String>,
) -> Result<Value, String> {
    if let Some(audio) = checked_manifest(answer, check_url)? {
        return dash_stream(answer, &audio);
    }
    let url = text(answer, "url").trim();
    if url.is_empty() {
        return Err("the extension returned no audio address".into());
    }
    // Parsers disagree about these characters, and the one that checks the
    // address is not the one that opens it.
    if url
        .chars()
        .any(|part| part.is_whitespace() || part.is_control() || part == '\\')
    {
        return Err("the extension returned an invalid audio address".into());
    }
    check_url(url).map_err(|error| format!("audio address refused: {error}"))?;
    let playlist = text(answer, "container").trim().eq_ignore_ascii_case("hls");
    let protocol = match lowercase(text(answer, "protocol").trim()).as_str() {
        "" if playlist => "hls",
        "" | "progressive" => "progressive",
        "hls" => "hls",
        _ => return Err("the extension returned an unknown stream protocol".into()),
    };
    described(answer, json!({"url":url,"protocol":protocol}))
}

/// Adds what the extension says about the audio to `stream`.
fn described(answer: &Value, mut stream: Value) -> Result<Value, String> {
    let headers = checked_headers(answer)?;
    if !headers.is_empty() {
        stream["headers"] = headers.into();
    }
    let mime_type = plain(text(answer, "mime_type"));
    let container = container(text(answer, "container"), &mime_type);
    for (key, value) in [
        ("mime_type", mime_type),
        ("container", container),
        ("codec", plain(text(answer, "codec"))),
        ("title", text(answer, "title").trim().into()),
        ("artist", text(answer, "artist").trim().into()),
        ("album", text(answer, "album").trim().into()),
        ("isrc", text(answer, "isrc").trim().into()),
        ("quality", text(answer, "quality").trim().into()),
    ] {
        if !value.is_empty() {
            stream[key] = value.into();
        }
    }
    for key in [
        "bitrate",
        "sample_rate",
        "bit_depth",
        "duration_ms",
        "expires_at",
        "range_bytes",
    ] {
        if answer[key].as_i64().is_some_and(|value| value > 0) {
            stream[key] = answer[key].clone();
        }
    }
    Ok(stream)
}

/// Reads the DASH manifest of an answer that has one, as text or in base64,
/// and checks every host it names.
fn checked_manifest(
    answer: &Value,
    check_url: &dyn Fn(&str) -> Result<(), String>,
) -> Result<Option<dash::DashAudio>, String> {
    let manifest = text(answer, "manifest").trim();
    if manifest.is_empty() {
        return Ok(None);
    }
    let audio = if manifest.starts_with('<') {
        dash::read(manifest)?
    } else {
        let bytes = STANDARD
            .decode(manifest)
            .map_err(|_| "the extension returned an invalid audio manifest")?;
        dash::read(&String::from_utf8_lossy(&bytes))?
    };
    let mut hosts = BTreeSet::new();
    for address in &audio.addresses {
        if hosts.insert(address.origin().ascii_serialization()) {
            check_url(address.as_str())
                .map_err(|error| format!("audio address refused: {error}"))?;
        }
    }
    Ok(Some(audio))
}

/// The answer for a song with a DASH manifest. What the extension says of
/// the audio goes before what the manifest does.
fn dash_stream(answer: &Value, audio: &dash::DashAudio) -> Result<Value, String> {
    let mut answer = answer.clone();
    for (key, value) in [("mime_type", &audio.mime_type), ("codec", &audio.codec)] {
        if text(&answer, key).trim().is_empty() {
            answer[key] = value.as_str().into();
        }
    }
    for (key, value) in [
        ("bitrate", audio.bitrate),
        ("sample_rate", audio.sample_rate),
        ("duration_ms", audio.duration_ms),
    ] {
        if answer[key].as_i64().is_none_or(|value| value <= 0) {
            answer[key] = json!(value);
        }
    }
    let address = audio.addresses[0].as_str();
    let stream = match &audio.playlist {
        Some(playlist) => json!({"url":address,"protocol":"hls","playlist":playlist}),
        None => json!({"url":address,"protocol":"progressive"}),
    };
    described(&answer, stream)
}

fn checked_headers(answer: &Value) -> Result<Map<String, Value>, String> {
    let mut headers = Map::new();
    let mut names = BTreeSet::new();
    for (name, value) in answer["headers"].as_object().into_iter().flatten() {
        let value = value.as_str().unwrap_or_default();
        let key = name.to_ascii_lowercase();
        // The player sets these for each request it makes.
        if matches!(
            key.as_str(),
            "host"
                | "content-length"
                | "transfer-encoding"
                | "connection"
                | "accept-encoding"
                | "range"
        ) {
            continue;
        }
        let token = |byte: u8| byte.is_ascii_alphanumeric() || b"!#$%&'*+-.^_`|~".contains(&byte);
        if name.is_empty()
            || !name.bytes().all(token)
            || !value.bytes().all(|byte| (b' '..=b'~').contains(&byte))
        {
            return Err("the extension returned an invalid request header".into());
        }
        if names.insert(key) {
            headers.insert(name.clone(), value.trim().into());
        }
    }
    if headers.len() > MAX_HEADERS {
        return Err("the extension returned too many request headers".into());
    }
    Ok(headers)
}

/// A short technical label, or nothing when it holds anything else.
fn plain(value: &str) -> String {
    let value = value.trim();
    if value.len() <= 200 && value.bytes().all(|byte| (b' '..=b'~').contains(&byte)) {
        value.into()
    } else {
        String::new()
    }
}

fn container(value: &str, mime_type: &str) -> String {
    let value = lowercase(value.trim().trim_start_matches('.'));
    match value.as_str() {
        "mp4" => return "m4a".into(),
        "hls" => return String::new(),
        _ if (1..=8).contains(&value.len())
            && value.bytes().all(|byte| byte.is_ascii_alphanumeric()) =>
        {
            return value;
        }
        _ => {}
    }
    let mime_type = mime_type.split(';').next().unwrap_or_default().trim();
    match lowercase(mime_type).as_str() {
        "audio/mp4" | "audio/m4a" | "audio/x-m4a" => "m4a",
        "audio/mpeg" | "audio/mp3" => "mp3",
        "audio/webm" => "webm",
        "audio/ogg" => "ogg",
        "audio/flac" | "audio/x-flac" => "flac",
        "audio/wav" | "audio/x-wav" | "audio/wave" => "wav",
        _ => "",
    }
    .into()
}

fn refusal(response: &Value, attempts: &[Value]) -> Value {
    let mut reply = json!({
        "success":false,
        "error":text(response, "error"),
        "error_type":text(response, "error_type"),
        "attempts":attempts,
    });
    if !text(response, "service").is_empty() {
        reply["provider"] = response["service"].clone();
    }
    if response["retry_after_seconds"]
        .as_i64()
        .is_some_and(|seconds| seconds > 0)
    {
        reply["retry_after_seconds"] = response["retry_after_seconds"].clone();
    }
    reply
}
