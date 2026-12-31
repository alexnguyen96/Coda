//! What an extension adds to the app beside songs: blocks on the app's own
//! pages, a page of its own, the web player of its service, and word of what
//! is playing. The answers are data, which the app checks and draws.

use super::Backend;
use crate::manager::ManagerError;
use crate::manifest::ExtensionManifest;
use mornye_core::cancellation::RequestLease;
use serde_json::{Value, json};
use std::sync::Arc;

struct Hook {
    name: &'static str,
    method: &'static str,
    timeout_ms: u64,
    /// The longest answer, as JSON.
    max_bytes: usize,
}

const HOOKS: [Hook; 8] = [
    Hook {
        name: "blocks",
        method: "getBlocks",
        timeout_ms: 15_000,
        max_bytes: 512 * 1024,
    },
    Hook {
        name: "tap",
        method: "onBlockTap",
        timeout_ms: 20_000,
        max_bytes: 256 * 1024,
    },
    Hook {
        name: "playback",
        method: "onPlaybackEvent",
        timeout_ms: 10_000,
        max_bytes: 64 * 1024,
    },
    Hook {
        name: "page",
        method: "getPage",
        timeout_ms: 15_000,
        max_bytes: 1024 * 1024,
    },
    Hook {
        name: "message",
        method: "onPageMessage",
        timeout_ms: 20_000,
        max_bytes: 512 * 1024,
    },
    Hook {
        name: "signIn",
        method: "onSignIn",
        timeout_ms: 20_000,
        max_bytes: 256 * 1024,
    },
    Hook {
        name: "player",
        method: "getWebPlayer",
        timeout_ms: 15_000,
        max_bytes: 512 * 1024,
    },
    Hook {
        name: "playerSong",
        method: "findWebPlayerSong",
        timeout_ms: 20_000,
        max_bytes: 64 * 1024,
    },
];

/// Why `manifest` may not be asked, if it may not.
fn refusal(manifest: &ExtensionManifest, hook: &str, arguments: &[Value]) -> Option<String> {
    let (offered, what) = match hook {
        "blocks" => (
            manifest.offers_surface(arguments.first().and_then(Value::as_str)),
            "adds nothing here",
        ),
        "tap" => (
            manifest.offers_surface(arguments.get(1).and_then(Value::as_str)),
            "adds nothing here",
        ),
        "playback" => (
            manifest.has_capability("playbackEvents"),
            "does not follow playback",
        ),
        "signIn" => (
            manifest.has_capability("webSignIn"),
            "does not sign in on websites",
        ),
        "player" | "playerSong" => (manifest.has_capability("webPlayer"), "has no web player"),
        _ => (manifest.has_capability("page"), "has no page"),
    };
    (!offered).then(|| format!("extension '{}' {what}", manifest.name))
}

impl Backend {
    /// Calls the `hook` of an extension with the JSON array `arguments_json`
    /// and returns what it answers, `null` when that is nothing. The call
    /// runs beside the searches of the extension.
    pub fn ask_extension_surface_json(
        &self,
        id: &str,
        hook: &str,
        arguments_json: &str,
        lease: Option<Arc<RequestLease>>,
    ) -> Result<String, String> {
        let _operation = self.enter()?;
        let hook = HOOKS
            .iter()
            .find(|known| known.name == hook)
            .ok_or_else(|| format!("unknown extension hook: {hook}"))?;
        let arguments = serde_json::from_str::<Vec<Value>>(arguments_json)
            .map_err(|error| format!("invalid extension hook arguments: {error}"))?;
        let manifest = self
            .manager
            .download_manifest(id)
            .map_err(|error| error.to_string())?;
        if let Some(refusal) = refusal(&manifest, hook.name, &arguments) {
            return Err(refusal);
        }
        let check = || {
            self.check()?;
            lease.as_ref().map_or(Ok(()), |lease| {
                lease.check_active().map_err(|error| error.to_string())
            })
        };
        self.metadata_provider_work_result(&check, |lease| {
            let answer = self.manager.worker(id, &lease)?.surface(
                hook.method,
                &json!(arguments).to_string(),
                hook.timeout_ms,
                &lease,
            )?;
            if answer.len() > hook.max_bytes {
                return Err(ManagerError(format!(
                    "the answer of {} is too long",
                    hook.method
                )));
            }
            Ok(answer)
        })
        .map_err(|error| error.to_string())
    }
}

#[cfg(test)]
#[path = "surfaces_tests.rs"]
mod tests;
