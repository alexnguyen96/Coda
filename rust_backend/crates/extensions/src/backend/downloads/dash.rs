//! Turns the DASH manifest of a song into what the players open: an HLS
//! playlist of the same parts, or the one file it names. Android and iOS
//! both read HLS with parts in fragmented MP4, so FLAC plays on each.

use roxmltree::{Document, Node};
use std::fmt::Write;
use url::Url;

/// The largest manifest that is read, and the most parts a song may have:
/// more than twenty hours in parts of four seconds.
const MAX_MANIFEST: usize = 1024 * 1024;
const MAX_PARTS: u64 = 20_000;

/// The audio a manifest describes.
#[derive(Debug)]
pub(super) struct DashAudio {
    /// Every address the player opens: the start of the file first, then its
    /// parts in order. A single file has one.
    pub addresses: Vec<Url>,
    /// The HLS playlist of the parts; none for a single file.
    pub playlist: Option<String>,
    pub mime_type: String,
    pub codec: String,
    pub bitrate: Option<u64>,
    pub sample_rate: Option<u64>,
    pub duration_ms: Option<u64>,
}

/// Reads `manifest`: the best audio of its only period.
pub(super) fn read(manifest: &str) -> Result<DashAudio, String> {
    if manifest.len() > MAX_MANIFEST {
        return Err("the audio manifest is too large".into());
    }
    let document = Document::parse(manifest)
        .map_err(|error| format!("the audio manifest cannot be read: {error}"))?;
    let root = document.root_element();
    if root.tag_name().name() != "MPD" {
        return Err("the audio manifest is not DASH".into());
    }
    if root.attribute("type") == Some("dynamic") {
        return Err("the audio manifest is of a live broadcast".into());
    }
    let mut periods = children(root, "Period");
    let period = periods.next().ok_or("the audio manifest is empty")?;
    if periods.next().is_some() {
        return Err("the audio manifest has several periods".into());
    }
    let (set, choice) = best_audio(period).ok_or("the audio manifest has no audio")?;
    let protected = |node| children(node, "ContentProtection").next().is_some();
    if protected(set) || protected(choice) {
        return Err("the audio is encrypted".into());
    }

    let levels = [root, period, set, choice];
    let base = base_address(&levels)?;
    let length = period
        .attribute("duration")
        .or_else(|| root.attribute("mediaPresentationDuration"))
        .and_then(seconds);
    let inherited = |name: &str| choice.attribute(name).or_else(|| set.attribute(name));
    let mut audio = DashAudio {
        addresses: Vec::new(),
        playlist: None,
        mime_type: inherited("mimeType").unwrap_or_default().into(),
        codec: inherited("codecs").unwrap_or_default().into(),
        bitrate: choice.attribute("bandwidth").and_then(number),
        sample_rate: inherited("audioSamplingRate").and_then(number),
        duration_ms: length.map(milliseconds),
    };

    let mut parts = Parts::default();
    // The nearest level says how the parts are named, the ones around it
    // what it leaves out.
    let near_first = [choice, set, period];
    let templates = levels_with(&near_first, "SegmentTemplate");
    let lists = levels_with(&near_first, "SegmentList");
    if !templates.is_empty() {
        parts.add_template(&templates, choice, length)?;
    } else if !lists.is_empty() {
        parts.add_list(&lists)?;
    } else {
        let file = base.ok_or("the audio manifest names no file")?;
        audio.addresses.push(file);
        return Ok(audio);
    }

    let address = |name: &str| resolve(base.as_ref(), name);
    let start = parts.start.as_deref().map(address).transpose()?;
    let media = parts
        .media
        .iter()
        .map(|(name, seconds)| Ok((address(name)?, *seconds)))
        .collect::<Result<Vec<_>, String>>()?;
    if media.is_empty() {
        return Err("the audio manifest has no parts".into());
    }
    let whole = media.iter().map(|(_, seconds)| seconds).sum::<f64>();
    if audio.duration_ms.is_none() && whole > 0.0 {
        audio.duration_ms = Some(milliseconds(whole));
    }
    audio.playlist = Some(playlist(start.as_ref(), &media));
    audio.addresses.extend(start);
    audio
        .addresses
        .extend(media.into_iter().map(|(address, _)| address));
    Ok(audio)
}

fn children<'a, 'input: 'a>(
    node: Node<'a, 'input>,
    name: &'static str,
) -> impl Iterator<Item = Node<'a, 'input>> {
    node.children()
        .filter(move |child| child.is_element() && child.tag_name().name() == name)
}

fn levels_with<'a, 'input>(
    levels: &[Node<'a, 'input>],
    name: &'static str,
) -> Vec<Node<'a, 'input>> {
    levels
        .iter()
        .filter_map(|level| children(*level, name).next())
        .collect()
}

/// The audio with the highest bit rate and the set it is in.
fn best_audio<'a, 'input>(
    period: Node<'a, 'input>,
) -> Option<(Node<'a, 'input>, Node<'a, 'input>)> {
    children(period, "AdaptationSet")
        .flat_map(|set| children(set, "Representation").map(move |choice| (set, choice)))
        .filter(|(set, choice)| {
            let is_audio = |name: &str| {
                choice
                    .attribute(name)
                    .or_else(|| set.attribute(name))
                    .map(|kind| kind.starts_with("audio"))
            };
            is_audio("mimeType")
                .or_else(|| is_audio("contentType"))
                .unwrap_or(true)
        })
        // The first of equals, where `max_by_key` takes the last.
        .reduce(|best, next| {
            let rate = |choice: Node| choice.attribute("bandwidth").and_then(number);
            if rate(next.1) > rate(best.1) {
                next
            } else {
                best
            }
        })
}

/// The parts by name, each with its length in seconds.
#[derive(Default)]
struct Parts {
    start: Option<String>,
    media: Vec<(String, f64)>,
}

impl Parts {
    fn add_template(
        &mut self,
        levels: &[Node],
        choice: Node,
        length: Option<f64>,
    ) -> Result<(), String> {
        let attribute = |name: &str| levels.iter().find_map(|level| level.attribute(name));
        let name = Name {
            representation: choice.attribute("id").unwrap_or_default(),
            bandwidth: choice.attribute("bandwidth").unwrap_or_default(),
        };
        let media = attribute("media").ok_or("the audio manifest names no parts")?;
        let scale = scale(attribute("timescale"))?;
        let first = attribute("startNumber").and_then(number).unwrap_or(1);
        self.start = attribute("initialization")
            .map(|start| name.fill(start, None))
            .transpose()?;
        let timeline = levels
            .iter()
            .find_map(|level| children(*level, "SegmentTimeline").next());
        if let Some(timeline) = timeline {
            for (index, (time, duration)) in times(timeline, scale, length)?.into_iter().enumerate()
            {
                let number = first + index as u64;
                self.media.push((
                    name.fill(media, Some((number, time)))?,
                    duration as f64 / scale,
                ));
            }
            return Ok(());
        }
        let duration = attribute("duration")
            .and_then(number)
            .filter(|duration| *duration > 0)
            .ok_or("the audio manifest does not say how long its parts are")?;
        let each = duration as f64 / scale;
        let count = match (attribute("endNumber").and_then(number), length) {
            (Some(last), _) if last >= first => last - first + 1,
            // A part that is only a rounding error long is none.
            (_, Some(length)) => (length / each - 0.001).ceil().max(1.0) as u64,
            _ => return Err("the audio manifest does not say how long the song is".into()),
        };
        if count > MAX_PARTS {
            return Err("the audio manifest has too many parts".into());
        }
        for index in 0..count {
            let left = length.map_or(each, |length| length - index as f64 * each);
            self.media.push((
                name.fill(media, Some((first + index, index * duration)))?,
                each.min(left.max(0.001)),
            ));
        }
        Ok(())
    }

    fn add_list(&mut self, levels: &[Node]) -> Result<(), String> {
        let attribute = |name: &str| levels.iter().find_map(|level| level.attribute(name));
        self.start = levels
            .iter()
            .find_map(|level| children(*level, "Initialization").next())
            .and_then(|start| start.attribute("sourceURL"))
            .map(str::to_owned);
        let scale = scale(attribute("timescale"))?;
        let each = attribute("duration").and_then(number).unwrap_or(0) as f64 / scale;
        for part in levels
            .iter()
            .flat_map(|level| children(*level, "SegmentURL"))
        {
            if part.attribute("mediaRange").is_some() {
                return Err("the audio manifest has parts of one file".into());
            }
            let media = part
                .attribute("media")
                .ok_or("the audio manifest has a part without a name")?;
            self.media.push((media.into(), each));
            if self.media.len() as u64 > MAX_PARTS {
                return Err("the audio manifest has too many parts".into());
            }
        }
        Ok(())
    }
}

/// The start and length of every part in `timeline`, in its own time scale.
fn times(timeline: Node, scale: f64, length: Option<f64>) -> Result<Vec<(u64, u64)>, String> {
    let rows = children(timeline, "S").collect::<Vec<_>>();
    let mut times = Vec::new();
    let mut at = 0_u64;
    for (index, row) in rows.iter().enumerate() {
        let value = |name: &str| row.attribute(name).and_then(number);
        at = value("t").unwrap_or(at);
        let duration = value("d")
            .filter(|duration| *duration > 0)
            .ok_or("the audio manifest has a part without a length")?;
        let again = match row.attribute("r").map(str::trim) {
            None => 0,
            // Repeats up to the next row, or the end of the song.
            Some(repeat) if repeat.starts_with('-') => {
                let until = rows
                    .get(index + 1)
                    .and_then(|next| next.attribute("t"))
                    .and_then(number)
                    .or_else(|| length.map(|length| (length * scale) as u64))
                    .ok_or("the audio manifest does not say how long the song is")?;
                until.saturating_sub(at).div_ceil(duration).max(1) - 1
            }
            Some(repeat) => number(repeat).ok_or("the audio manifest has an invalid part")?,
        };
        if again >= MAX_PARTS - times.len() as u64 {
            return Err("the audio manifest has too many parts".into());
        }
        for _ in 0..=again {
            times.push((at, duration));
            at = at
                .checked_add(duration)
                .ok_or("the audio manifest has an invalid part")?;
        }
    }
    Ok(times)
}

/// Fills the `$...$` fields of a part's name.
struct Name<'a> {
    representation: &'a str,
    bandwidth: &'a str,
}

impl Name<'_> {
    fn fill(&self, template: &str, part: Option<(u64, u64)>) -> Result<String, String> {
        const INVALID: &str = "the audio manifest has an invalid part name";
        let mut name = String::with_capacity(template.len() + 16);
        let mut rest = template;
        while let Some(from) = rest.find('$') {
            name.push_str(&rest[..from]);
            let field = &rest[from + 1..];
            let to = field.find('$').ok_or(INVALID)?;
            rest = &field[to + 1..];
            // As in `Number%05d`.
            let (field, digits) = match field[..to].split_once("%0") {
                Some((field, width)) => (
                    field,
                    width
                        .strip_suffix('d')
                        .and_then(|width| width.parse::<usize>().ok())
                        .filter(|width| *width <= 20)
                        .ok_or(INVALID)?,
                ),
                None => (&field[..to], 0),
            };
            let value = match (field, part) {
                ("", _) => "$".into(),
                ("RepresentationID", _) => self.representation.into(),
                ("Bandwidth", _) => self.bandwidth.into(),
                ("Number", Some((number, _))) => number.to_string(),
                ("Time", Some((_, time))) => time.to_string(),
                _ => return Err(INVALID.into()),
            };
            let _ = write!(name, "{value:0>digits$}");
        }
        name.push_str(rest);
        Ok(name)
    }
}

/// The address relative names start from, with every level's own `BaseURL`.
fn base_address(levels: &[Node]) -> Result<Option<Url>, String> {
    let mut base = None;
    for level in levels {
        let Some(own) = children(*level, "BaseURL").next() else {
            continue;
        };
        base = Some(resolve(base.as_ref(), own.text().unwrap_or_default())?);
    }
    Ok(base)
}

fn resolve(base: Option<&Url>, name: &str) -> Result<Url, String> {
    let name = name.trim();
    match base {
        Some(base) => base.join(name),
        None => Url::parse(name),
    }
    .map_err(|_| "the audio manifest has an address that leads nowhere".into())
}

fn playlist(start: Option<&Url>, parts: &[(Url, f64)]) -> String {
    let longest = parts
        .iter()
        .map(|(_, seconds)| *seconds)
        .fold(1.0, f64::max);
    let mut text = format!(
        "#EXTM3U\n#EXT-X-VERSION:7\n#EXT-X-TARGETDURATION:{}\n\
         #EXT-X-MEDIA-SEQUENCE:0\n#EXT-X-PLAYLIST-TYPE:VOD\n",
        longest.ceil() as u64
    );
    if let Some(start) = start {
        let _ = writeln!(text, "#EXT-X-MAP:URI=\"{}\"", quoted(start));
    }
    for (address, seconds) in parts {
        let _ = writeln!(text, "#EXTINF:{seconds:.5},\n{address}");
    }
    text.push_str("#EXT-X-ENDLIST\n");
    text
}

fn quoted(address: &Url) -> String {
    address.as_str().replace('"', "%22")
}

fn number(value: &str) -> Option<u64> {
    value.trim().parse().ok()
}

fn scale(value: Option<&str>) -> Result<f64, String> {
    match value.map(number) {
        None => Ok(1.0),
        Some(Some(scale)) if scale > 0 => Ok(scale as f64),
        _ => Err("the audio manifest has an invalid time scale".into()),
    }
}

fn milliseconds(seconds: f64) -> u64 {
    (seconds * 1000.0).round() as u64
}

/// The seconds in an XML duration such as `PT3M21.5S`; none with years or
/// months, whose length varies.
fn seconds(value: &str) -> Option<f64> {
    let (days, time) = match value.trim().strip_prefix('P')?.split_once('T') {
        Some((days, time)) => (days, time),
        None => (value.trim().strip_prefix('P')?, ""),
    };
    let mut total = 0.0;
    let mut add = |mut text: &str, units: &[(char, f64)]| {
        while !text.is_empty() {
            let end = text.find(|part: char| part.is_ascii_alphabetic())?;
            let count = text[..end].parse::<f64>().ok()?;
            let unit = text[end..].chars().next()?;
            let (_, length) = units.iter().find(|(name, _)| *name == unit)?;
            if length.is_infinite() && count != 0.0 {
                return None;
            }
            if count != 0.0 {
                total += count * length;
            }
            text = &text[end + 1..];
        }
        Some(())
    };
    add(
        days,
        &[('Y', f64::INFINITY), ('M', f64::INFINITY), ('D', 86_400.0)],
    )?;
    add(time, &[('H', 3600.0), ('M', 60.0), ('S', 1.0)])?;
    (total.is_finite() && total > 0.0).then_some(total)
}
