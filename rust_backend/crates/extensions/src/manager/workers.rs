//! Provider calls in an isolated worker VM. A call running in the primary VM
//! does not delay them, and interrupting one leaves the primary VM open.

use super::downloads::Borrowed;
use super::metadata::track_input;
use super::providers::{run_provider_method, verification_error};
use super::*;
use crate::download::native_error_response;

pub(crate) struct Worker<'a>(Borrowed<'a>);

pub(crate) struct StreamFailure {
    pub kind: String,
    pub message: String,
}

impl StreamFailure {
    pub(crate) fn new(kind: &str, message: impl Into<String>) -> Self {
        Self {
            kind: kind.into(),
            message: message.into(),
        }
    }
}

impl ExtensionManager {
    pub(crate) fn worker(
        &self,
        id: &str,
        lease: &Arc<RequestLease>,
    ) -> Result<Worker<'_>, ManagerError> {
        let entry = self.get(id)?;
        if !entry.status.read().expect("extension status lock").enabled {
            return Err(error(format!("extension '{id}' is disabled")));
        }
        let mut borrowed = self.borrow_beside(entry, lease)?;
        borrowed.healthy = true;
        Ok(Worker(borrowed))
    }
}

impl Worker<'_> {
    /// Whether the extension's shared session has to be verified by the user.
    pub(crate) fn needs_verification(
        &self,
        timeout_ms: u64,
        lease: &Arc<RequestLease>,
    ) -> Result<bool, ManagerError> {
        let manifest = &self.0.entry.manifest;
        if manifest.signed_session.is_none()
            || self.0.manager.account_download_enabled(&manifest.name)?
        {
            return Ok(false);
        }
        self.0
            .runtime
            .preflight_signed_session(Some(Arc::clone(lease)), timeout_ms.max(1))
            .map_err(|failure| error(failure.to_string()))
    }

    pub(crate) fn availability(
        &mut self,
        request: ProviderAvailabilityRequest,
        timeout_ms: u64,
        lease: &Arc<RequestLease>,
    ) -> Result<Value, ManagerError> {
        self.provider_method(
            "checkAvailability",
            &request.into_arguments(),
            timeout_ms,
            lease,
        )
    }

    pub(crate) fn enrich_track(
        &mut self,
        track: &str,
        timeout_ms: u64,
        lease: &Arc<RequestLease>,
    ) -> Result<Value, ManagerError> {
        let (_, input) = track_input(track)?;
        self.provider_method(
            "enrichTrack",
            &json!([input]).to_string(),
            timeout_ms,
            lease,
        )
    }

    /// The answer of `getMusicVideo`, whose addresses are not checked yet.
    pub(crate) fn music_video(
        &mut self,
        arguments: &str,
        timeout_ms: u64,
        lease: &Arc<RequestLease>,
    ) -> Result<Value, ManagerError> {
        self.provider_method("getMusicVideo", arguments, timeout_ms, lease)
    }

    /// The answer of a method that adds something to the app's own pages, as
    /// the JSON the extension made of it.
    pub(crate) fn surface(
        &mut self,
        method: &str,
        arguments: &str,
        timeout_ms: u64,
        lease: &Arc<RequestLease>,
    ) -> Result<String, ManagerError> {
        self.0.healthy = false;
        let response = self
            .0
            .runtime
            .call_provider_operation(
                method,
                arguments,
                Some(Arc::clone(lease)),
                timeout_ms.max(1),
                String::new(),
            )
            .map_err(|failure| match failure {
                ExtensionError::Timeout => error(format!(
                    "{method} timeout: extension took too long to respond"
                )),
                ExtensionError::Cancelled(cause) => error(cause.to_string()),
                other => cause(&format!("{method} failed"), other),
            })?;
        let response: Value =
            serde_json::from_str(&response).map_err(|failure| error(failure.to_string()))?;
        self.0.healthy = true;
        if let Some(message) = response.get("parseError").and_then(Value::as_str) {
            return Err(error(format!("failed to read {method}: {message}")));
        }
        Ok(response["value"].to_string())
    }

    fn provider_method(
        &mut self,
        method: &str,
        arguments: &str,
        timeout_ms: u64,
        lease: &Arc<RequestLease>,
    ) -> Result<Value, ManagerError> {
        self.0.healthy = false;
        let result = run_provider_method(
            &self.0.entry.manifest,
            &self.0.runtime,
            method,
            arguments,
            Some(Arc::clone(lease)),
            timeout_ms.max(1),
            "",
        );
        self.0.healthy = result.is_ok();
        result
    }

    /// Asks for the audio address. The answer has the documented fields and
    /// types, but its address and headers have not been checked.
    pub(crate) fn resolve_stream(
        &mut self,
        track_id: &str,
        quality: &str,
        options: &Value,
        timeout_ms: u64,
        lease: &Arc<RequestLease>,
    ) -> Result<Value, StreamFailure> {
        let runtime = &self.0.runtime;
        self.0.healthy = false;
        runtime.take_verification_url();
        let response = runtime.call_provider_operation(
            "resolveStream",
            &json!([track_id, quality, options]).to_string(),
            Some(Arc::clone(lease)),
            timeout_ms.max(1),
            String::new(),
        );
        let verification = || {
            (!runtime.take_verification_url().is_empty()).then(|| {
                let failure = verification_error(&self.0.entry.manifest.name);
                StreamFailure::new("verification_required", failure.to_string())
            })
        };
        let response = match response {
            Ok(response) => response,
            Err(ExtensionError::Timeout) => {
                return Err(StreamFailure::new(
                    "timeout",
                    "stream resolution timeout: extension took too long to resolve an audio stream",
                ));
            }
            Err(ExtensionError::Closed) => {
                return Err(StreamFailure::new(
                    "provider_unavailable",
                    "extension is disabled or no longer installed",
                ));
            }
            Err(failure) => {
                return Err(verification().unwrap_or_else(|| script_failure(&failure.to_string())));
            }
        };
        let mut response: Value = serde_json::from_str(&response)
            .map_err(|failure| StreamFailure::new("script_error", failure.to_string()))?;
        if let Some(message) = response.get("parseError").and_then(Value::as_str) {
            return Err(StreamFailure::new(
                "script_error",
                format!("failed to parse stream: {message}"),
            ));
        }
        let pending = verification();
        self.0.healthy = true;
        let value = response["value"].take();
        if value.is_null() {
            return Err(pending.unwrap_or_else(|| {
                StreamFailure::new("not_found", "the extension found no audio for this song")
            }));
        }
        Ok(value)
    }

    /// The network permission check the extension's own requests pass.
    pub(crate) fn check_url(&self, url: &str) -> Result<(), String> {
        self.0
            .runtime
            .network_session()
            .ok_or_else(|| "network access is unavailable".to_owned())?
            .validate_url(url)
    }
}

/// An extension reports a failure by throwing, so its words tell the kind.
/// They cannot claim a storage refusal or that the listener stopped the song.
fn script_failure(message: &str) -> StreamFailure {
    let response = native_error_response(message);
    let kind = response["error_type"].as_str().unwrap_or_default();
    StreamFailure::new(
        if matches!(kind, "unknown" | "permission" | "cancelled") {
            "script_error"
        } else {
            kind
        },
        message,
    )
}
