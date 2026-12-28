//! As much of Apple's binary property lists as AirPlay 2 needs: the messages
//! that set up a session, and the answers to them.

/// Deeper than any answer goes.
const DEPTH: usize = 8;

#[derive(Debug, Clone, PartialEq)]
pub(crate) enum Value {
    Bool(bool),
    Int(u64),
    Real(f64),
    Text(String),
    Data(Vec<u8>),
    List(Vec<Value>),
    Map(Vec<(String, Value)>),
    /// Of no interest here, such as a date.
    Other,
}

impl From<bool> for Value {
    fn from(value: bool) -> Self {
        Self::Bool(value)
    }
}

impl From<u64> for Value {
    fn from(value: u64) -> Self {
        Self::Int(value)
    }
}

impl From<&str> for Value {
    fn from(value: &str) -> Self {
        Self::Text(value.into())
    }
}

/// A dictionary of `fields`.
pub(crate) fn map<const N: usize>(fields: [(&str, Value); N]) -> Value {
    let named = |(name, value): (&str, Value)| (name.to_owned(), value);
    Value::Map(fields.into_iter().map(named).collect())
}

impl Value {
    pub(crate) fn get(&self, name: &str) -> Option<&Value> {
        match self {
            Self::Map(fields) => fields
                .iter()
                .find(|(key, _)| key == name)
                .map(|(_, value)| value),
            _ => None,
        }
    }

    pub(crate) fn first(&self) -> Option<&Value> {
        match self {
            Self::List(items) => items.first(),
            _ => None,
        }
    }

    pub(crate) fn number(&self) -> Option<f64> {
        match self {
            Self::Int(value) => Some(*value as f64),
            Self::Real(value) => Some(*value),
            _ => None,
        }
    }

    /// The port called `name`.
    pub(crate) fn port(&self, name: &str) -> Option<u16> {
        match self.get(name)? {
            Self::Int(port) => u16::try_from(*port).ok().filter(|port| *port != 0),
            _ => None,
        }
    }

    pub(crate) fn encode(&self) -> Vec<u8> {
        let mut objects = Vec::new();
        add(self, &mut objects);
        let mut out = b"bplist00".to_vec();
        let mut offsets = Vec::with_capacity(objects.len());
        for object in &objects {
            offsets.push(out.len() as u32);
            out.extend(object);
        }
        let table = out.len() as u64;
        for offset in offsets {
            out.extend(offset.to_be_bytes());
        }
        // Four bytes to an offset and two to a reference.
        out.extend([0, 0, 0, 0, 0, 0, 4, 2]);
        out.extend((objects.len() as u64).to_be_bytes());
        out.extend(0_u64.to_be_bytes());
        out.extend(table.to_be_bytes());
        out
    }

    pub(crate) fn decode(bytes: &[u8]) -> Option<Self> {
        let body = bytes.strip_prefix(b"bplist00")?;
        let trailer = body.get(body.len().checked_sub(32)?..)?;
        let count = usize::try_from(unsigned(&trailer[8..16])).ok()?;
        let top = usize::try_from(unsigned(&trailer[16..24])).ok()?;
        let table = usize::try_from(unsigned(&trailer[24..])).ok()?;
        let reader = Reader {
            bytes,
            offset: usize::from(trailer[6]),
            reference: usize::from(trailer[7]),
            count,
            table,
        };
        ((1..=8).contains(&reader.offset) && (1..=8).contains(&reader.reference))
            .then(|| reader.object(top, DEPTH))?
    }
}

/// Appends `value` with all it holds, and returns the number it got.
fn add(value: &Value, objects: &mut Vec<Vec<u8>>) -> u16 {
    let number = objects.len();
    objects.push(Vec::new());
    let object = match value {
        Value::Bool(value) => vec![if *value { 9 } else { 8 }],
        Value::Int(value) => int(*value),
        Value::Real(value) => [&[0x23][..], &value.to_be_bytes()].concat(),
        Value::Text(text) if text.is_ascii() => sized(0x50, text.len(), text.as_bytes()),
        Value::Text(text) => {
            let units: Vec<u16> = text.encode_utf16().collect();
            let bytes: Vec<u8> = units.iter().flat_map(|unit| unit.to_be_bytes()).collect();
            sized(0x60, units.len(), &bytes)
        }
        Value::Data(data) => sized(0x40, data.len(), data),
        Value::List(items) => {
            let items: Vec<u8> = items
                .iter()
                .flat_map(|item| add(item, objects).to_be_bytes())
                .collect();
            sized(0xa0, items.len() / 2, &items)
        }
        Value::Map(fields) => {
            let mut references = Vec::new();
            for (name, _) in fields {
                let name = add(&Value::Text(name.clone()), objects);
                references.extend(name.to_be_bytes());
            }
            for (_, value) in fields {
                references.extend(add(value, objects).to_be_bytes());
            }
            sized(0xd0, fields.len(), &references)
        }
        Value::Other => vec![0],
    };
    objects[number] = object;
    number as u16
}

fn int(value: u64) -> Vec<u8> {
    // Eight bytes are signed, so what is larger takes sixteen.
    if value > i64::MAX as u64 {
        [&[0x14][..], &u128::from(value).to_be_bytes()].concat()
    } else {
        [&[0x13][..], &value.to_be_bytes()].concat()
    }
}

fn sized(kind: u8, length: usize, content: &[u8]) -> Vec<u8> {
    let mut out = if length < 15 {
        vec![kind | length as u8]
    } else {
        [vec![kind | 15], int(length as u64)].concat()
    };
    out.extend(content);
    out
}

fn unsigned(bytes: &[u8]) -> u64 {
    bytes
        .iter()
        .fold(0, |sum, byte| (sum << 8) | u64::from(*byte))
}

struct Reader<'a> {
    bytes: &'a [u8],
    /// Bytes to an offset, and to a reference.
    offset: usize,
    reference: usize,
    count: usize,
    table: usize,
}

impl Reader<'_> {
    fn slice(&self, at: usize, length: usize) -> Option<&[u8]> {
        self.bytes.get(at..at.checked_add(length)?)
    }

    fn object(&self, number: usize, depth: usize) -> Option<Value> {
        if number >= self.count || depth == 0 {
            return None;
        }
        let entry = self.table.checked_add(number.checked_mul(self.offset)?)?;
        let at = usize::try_from(unsigned(self.slice(entry, self.offset)?)).ok()?;
        let marker = *self.bytes.get(at)?;
        let (kind, low) = (marker >> 4, marker & 15);
        let mut start = at + 1;
        let mut length = usize::from(low);
        if low == 15 && matches!(kind, 4..=6 | 10 | 13) {
            let size = 1_usize << (self.bytes.get(start)? & 15).min(3);
            length = usize::try_from(unsigned(self.slice(start + 1, size)?)).ok()?;
            start += 1 + size;
        }
        Some(match kind {
            0 if low == 8 || low == 9 => Value::Bool(low == 9),
            1 if low <= 4 => {
                let bytes = self.slice(start, 1 << low)?;
                Value::Int(unsigned(&bytes[bytes.len().saturating_sub(8)..]))
            }
            2 if low == 2 => {
                let bytes = self.slice(start, 4)?.try_into().ok()?;
                Value::Real(f32::from_be_bytes(bytes).into())
            }
            2 if low == 3 => {
                let bytes = self.slice(start, 8)?.try_into().ok()?;
                Value::Real(f64::from_be_bytes(bytes))
            }
            4 => Value::Data(self.slice(start, length)?.to_vec()),
            5 => Value::Text(String::from_utf8_lossy(self.slice(start, length)?).into()),
            6 => {
                let bytes = self.slice(start, length.checked_mul(2)?)?;
                let (units, _) = bytes.as_chunks();
                let units: Vec<u16> = units.iter().map(|unit| u16::from_be_bytes(*unit)).collect();
                Value::Text(String::from_utf16_lossy(&units))
            }
            10 => Value::List(self.objects(start, length, depth)?),
            13 => {
                let names = self.objects(start, length, depth)?;
                let values = start.checked_add(length.checked_mul(self.reference)?)?;
                let values = self.objects(values, length, depth)?;
                let mut fields = Vec::with_capacity(length);
                for (name, value) in names.into_iter().zip(values) {
                    if let Value::Text(name) = name {
                        fields.push((name, value));
                    }
                }
                Value::Map(fields)
            }
            _ => Value::Other,
        })
    }

    /// The `length` objects whose references start at `at`.
    fn objects(&self, at: usize, length: usize, depth: usize) -> Option<Vec<Value>> {
        self.slice(at, length.checked_mul(self.reference)?)?
            .chunks_exact(self.reference)
            .map(|number| self.object(usize::try_from(unsigned(number)).ok()?, depth - 1))
            .collect()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn what_is_written_is_read_again() {
        let value = map([
            ("on", true.into()),
            ("off", false.into()),
            ("port", 7000_u64.into()),
            ("large", u64::MAX.into()),
            ("volume", Value::Real(-20.5)),
            ("name", "Den".into()),
            ("wide", "Küche".into()),
            ("long", "a name of more than fifteen letters".into()),
            ("key", Value::Data((0..32).collect())),
            (
                "streams",
                Value::List(vec![map([("type", 96_u64.into())]), Value::List(vec![])]),
            ),
        ]);
        let bytes = value.encode();
        assert_eq!(Value::decode(&bytes), Some(value.clone()));
        assert_eq!(value.port("port"), Some(7000));
        assert_eq!(value.port("large"), None);
        assert_eq!(value.get("volume").unwrap().number(), Some(-20.5));
        // Cut or changed anywhere, it is refused or read as something else,
        // and never more than that.
        for at in 0..bytes.len() {
            let _ = Value::decode(&bytes[..at]);
            for bit in 0..8 {
                let mut wrong = bytes.clone();
                wrong[at] ^= 1 << bit;
                let _ = Value::decode(&wrong);
            }
        }
    }

    /// Written by Python's plistlib, which packs its numbers tightly.
    #[test]
    fn an_answer_with_small_numbers_is_read() {
        let bytes = PYTHON
            .split_whitespace()
            .collect::<String>()
            .as_bytes()
            .chunks(2)
            .map(|pair| u8::from_str_radix(std::str::from_utf8(pair).unwrap(), 16).unwrap())
            .collect::<Vec<_>>();
        let answer = Value::decode(&bytes).unwrap();
        let stream = answer.get("streams").unwrap().first().unwrap();
        assert_eq!(stream.port("dataPort"), Some(49152));
        assert_eq!(stream.port("controlPort"), Some(300));
        assert_eq!(answer.get("initialVolume").unwrap().number(), Some(-15.0));
        assert_eq!(answer.get("missing"), None);
    }

    const PYTHON: &str = "\
        62706c6973743030d30102030405065d696e697469616c566f6c756d65546e61 \
        6d655773747265616d7323c02e0000000000005344656ea107d308090a0b0c0d \
        5b636f6e74726f6c506f72745864617461506f7274547479706511012c11c000 \
        1060080f1d222a333739404c555a5d600000000000000101000000000000000e \
        00000000000000000000000000000062";
}
