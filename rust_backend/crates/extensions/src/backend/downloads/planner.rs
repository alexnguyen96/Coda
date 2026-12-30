//! The provider loop that downloads and streams share: whom to ask next, what
//! ends the search, and which failure the app is told about.

use super::metadata::preferred_track_id;
use super::result::{asked, failure, stopped};
use super::{stop_resolution, uses_download_tickets};
use crate::backend::Backend;
use crate::manager::ProviderKind;
use crate::manifest::ExtensionManifest;
use mornye_core::cancellation::RequestLease;
use mornye_core::downloads::DownloadRequest;
use mornye_core::metadata::reenrich::text;
use serde_json::{Value, json};
use std::collections::VecDeque;
use std::sync::Arc;

pub(super) enum Outcome {
    Retry(Value),
    // Successful downloads and host finalization failures are both terminal.
    Final(Value),
}

pub(super) struct Plan {
    pub request: DownloadRequest,
    /// The provider chosen by the user, or the only one allowed to answer.
    pub selected: String,
    pub priority: Vec<String>,
    /// Asks the source of the song first, by the song's own id.
    pub direct: bool,
}

/// What is asked of each provider in turn.
pub(super) trait ProviderTask {
    const KIND: ProviderKind;
    /// Starts the message of a failure which ends the plan.
    const FAILED: &'static str;
    const NO_PROVIDER: &'static str;

    fn availability(
        &mut self,
        request: &mut DownloadRequest,
        manifest: &ExtensionManifest,
        direct: bool,
    ) -> Result<Value, String>;

    fn attempt(
        &mut self,
        request: &DownloadRequest,
        manifest: &ExtensionManifest,
        availability: &Value,
        direct: bool,
    ) -> Result<Outcome, String>;

    /// The same failure would meet every other provider.
    fn stops_all(&self, _kind: &str, _message: &str) -> bool {
        false
    }

    /// The source could not answer directly; the others are asked next.
    fn before_fallback(
        &mut self,
        _request: &DownloadRequest,
        _selected: &mut String,
        _priority: &mut Vec<String>,
    ) -> Result<(), String> {
        Ok(())
    }

    fn verification_pending(&mut self, _request: &DownloadRequest) {}

    /// Who is asked `next` if the one asked now has nothing, and whether they
    /// may answer before it.
    fn upcoming(&mut self, _may_pass: bool, _next: Vec<String>) {}

    fn refused(&mut self, _id: &str, _response: &Value) {}
}

impl Backend {
    pub(super) fn run_plan<T: ProviderTask>(
        &self,
        plan: Plan,
        task: &mut T,
        lease: &Arc<RequestLease>,
    ) -> Result<Value, String> {
        let Plan {
            mut request,
            mut selected,
            priority,
            direct,
        } = plan;
        let check = || {
            self.check()
                .and_then(|()| lease.check_active().map_err(|error| error.to_string()))
        };
        // An extension can be removed while it is asked for a stream. That
        // only takes this one provider out of the plan.
        let account_mode = |id: &str| match self.account_download_enabled(id) {
            Err(_) if T::KIND == ProviderKind::Stream => Ok(false),
            enabled => enabled.map_err(|error| error.to_string()),
        };
        let failed = |id: &str, message: &str, kind: &str, retry: i64| {
            failure(id, &format!("{}: {message}", T::FAILED), kind, retry)
        };
        let excluded = request.duration_retry_exclude.clone().unwrap_or_default();
        let mut last: Option<Value> = None;
        // A later catalog miss says nothing about a provider that matched
        // the recording but could not deliver it. Keep its retry information.
        let mut remember_failure = |response: Value| {
            let catalog_miss =
                |value: &Value| matches!(text(value, "error_type"), "unknown" | "not_found");
            if !catalog_miss(&response) || last.as_ref().is_none_or(catalog_miss) {
                last = Some(response);
            }
        };
        // A challenge from an optional provider should only interrupt the
        // queue if none of the remaining providers can supply the recording.
        let mut pending_verification = None;
        let mut tried = excluded.clone();
        let mut attempts = VecDeque::new();
        if direct {
            attempts.push_back((request.source.clone(), true));
        }
        let mut fallback = Some(priority);
        loop {
            if attempts.is_empty() {
                let Some(mut priority) = fallback.take() else {
                    break;
                };
                task.before_fallback(&request, &mut selected, &mut priority)?;
                let protected = if selected.is_empty() {
                    &request.source
                } else {
                    &selected
                };
                let priority = self.prioritize_healthy_downloads(priority, protected, &selected)?;
                attempts.extend(priority.into_iter().map(|id| (id, false)));
            }
            let Some((id, direct)) = attempts.pop_front() else {
                break;
            };
            check()?;
            if id.is_empty()
                || excluded.contains(&id)
                || (!direct
                    && id != selected
                    && !self
                        .fallback_allowed(&id)
                        .map_err(|error| error.to_string())?)
            {
                continue;
            }
            let Ok(manifest) = self.download_manifest(&id) else {
                continue;
            };
            if !T::KIND.offered_by(&manifest) {
                continue;
            }
            // A direct source may also appear in the fallback order. Its
            // signed operation already consumed the retry budget.
            if tried.contains(&manifest.name) && uses_download_tickets(&manifest) {
                continue;
            }
            tried.insert(manifest.name.clone());
            let own_account = account_mode(&id)?;
            let optional = request.use_fallback && id != selected && !own_account;
            if T::KIND == ProviderKind::Stream {
                let next = |id: &str| {
                    !excluded.contains(id)
                        && !tried.contains(id)
                        && self.fallback_allowed(id).unwrap_or(false)
                        && !account_mode(id).unwrap_or(true)
                        && self
                            .download_manifest(id)
                            .is_ok_and(|manifest| T::KIND.offered_by(&manifest))
                };
                let next = attempts
                    .iter()
                    .filter(|(id, _)| request.use_fallback && !own_account && next(id))
                    .map(|(id, _)| id.clone())
                    .collect();
                task.upcoming(optional, next);
            }
            let available = task.availability(&mut request, &manifest, direct);
            check()?;
            let availability = match available {
                Ok(value) => value,
                Err(error) => {
                    let response = failure(&id, &error, "", 0);
                    task.refused(&id, &response);
                    if own_account
                        || matches!(
                            text(&response, "error_type"),
                            "clock_skew" | "rate_limited" | "server_busy"
                        )
                    {
                        return Ok(asked(response, tried.len()));
                    }
                    if response["error_type"] == "verification_required" {
                        let challenge = failed(&id, &error, "verification_required", 0);
                        if optional {
                            pending_verification.get_or_insert(challenge);
                            continue;
                        }
                        task.verification_pending(&request);
                        return Ok(challenge);
                    }
                    remember_failure(response);
                    continue;
                }
            };
            let stop = availability["skip_fallback"] == true || own_account;
            if availability["available"] != true {
                let reason = text(&availability, "reason").trim();
                let response = failure(
                    &id,
                    if reason.is_empty() {
                        "No matching track available from this provider"
                    } else {
                        reason
                    },
                    "",
                    availability["retry_after_seconds"]
                        .as_i64()
                        .unwrap_or_default(),
                );
                task.refused(&id, &response);
                if stop {
                    return Ok(asked(stopped(&id, &availability, ""), tried.len()));
                }
                if optional && response["error_type"] == "verification_required" {
                    pending_verification.get_or_insert(response);
                } else {
                    remember_failure(response);
                }
                continue;
            }
            let track_id = if id == request.source {
                preferred_track_id(&request, &manifest, text(&availability, "track_id"))
            } else {
                text(&availability, "track_id").to_owned()
            };
            let mut attempt = request.clone();
            attempt.download_provider = id.clone();
            attempt.provider_track_id = track_id;
            if !direct {
                attempt.output_ext.clear();
            }
            let outcome = task.attempt(&attempt, &manifest, &availability, direct)?;
            check()?;
            let response = match outcome {
                Outcome::Final(mut response) => {
                    // A platform may only learn the duration after decoding.
                    // Resume with the same fallback policy and no repeated attempts.
                    if T::KIND == ProviderKind::Download
                        && response["success"] == true
                        && response["already_exists"] != true
                        && request.use_fallback
                        && !stop
                        && !(direct && manifest.stops_provider_fallback())
                        && (attempts.iter().any(|(id, _)| !tried.contains(id))
                            || fallback
                                .as_ref()
                                .is_some_and(|ids| ids.iter().any(|id| !tried.contains(id))))
                    {
                        response["duration_retry_exclude"] = json!(tried);
                    }
                    return Ok(response);
                }
                Outcome::Retry(response) => response,
            };
            task.refused(&id, &response);
            let message = text(&response, "error");
            let kind = text(&response, "error_type");
            let retry = response["retry_after_seconds"].as_i64().unwrap_or_default();
            if stop_resolution(&manifest, kind) {
                return Ok(asked(response, tried.len()));
            }
            if own_account || account_mode(&id)? {
                return Ok(asked(failed(&id, message, kind, retry), tried.len()));
            }
            if kind == "verification_required" {
                let challenge = failed(&id, message, kind, retry);
                if optional && !stop {
                    pending_verification.get_or_insert(challenge);
                    continue;
                }
                task.verification_pending(&request);
                return Ok(challenge);
            }
            if task.stops_all(kind, message) {
                return Ok(failed(&id, message, "permission", retry));
            }
            if stop {
                return Ok(asked(stopped(&id, &availability, message), tried.len()));
            }
            if direct && id == selected && manifest.stops_provider_fallback() {
                return Ok(asked(failed(&id, message, kind, retry), tried.len()));
            }
            remember_failure(response);
        }
        check()?;
        if let Some(challenge) = pending_verification {
            task.verification_pending(&request);
            return Ok(asked(challenge, tried.len()));
        }
        Ok(match last {
            Some(mut last) => {
                if tried.len() > 1 {
                    last["error"] = format!(
                        "All providers failed. {} reported {}",
                        text(&last, "service"),
                        text(&last, "error")
                    )
                    .into();
                }
                if last["error_type"] == "unknown" {
                    last["error_type"] = "not_found".into();
                }
                asked(last, tried.len())
            }
            None => failure("", T::NO_PROVIDER, "not_found", 0),
        })
    }
}
