//! The few Protocol Buffers messages the access points speak, by field number.

/// Writes a message field by field.
#[derive(Default)]
pub(crate) struct Writer(Vec<u8>);

impl Writer {
    fn varint(&mut self, mut value: u64) {
        while value > 0x7f {
            self.0.push(value as u8 | 0x80);
            value >>= 7;
        }
        self.0.push(value as u8);
    }

    pub(crate) fn number(mut self, field: u32, value: u64) -> Self {
        self.varint(u64::from(field) << 3);
        self.varint(value);
        self
    }

    pub(crate) fn bytes(mut self, field: u32, value: impl AsRef<[u8]>) -> Self {
        let value = value.as_ref();
        self.varint(u64::from(field) << 3 | 2);
        self.varint(value.len() as u64);
        self.0.extend_from_slice(value);
        self
    }

    pub(crate) fn message(self, field: u32, value: Writer) -> Self {
        self.bytes(field, value.0)
    }

    pub(crate) fn finish(self) -> Vec<u8> {
        self.0
    }
}

pub(crate) enum Value<'a> {
    Number(u64),
    Bytes(&'a [u8]),
}

fn varint(data: &mut &[u8]) -> Option<u64> {
    let mut value = 0;
    for shift in (0..64).step_by(7) {
        let (&byte, rest) = data.split_first()?;
        *data = rest;
        value |= u64::from(byte & 0x7f) << shift;
        if byte < 0x80 {
            return Some(value);
        }
    }
    None
}

fn take<'a>(data: &mut &'a [u8], length: u64) -> Option<&'a [u8]> {
    let (head, rest) = data.split_at_checked(usize::try_from(length).ok()?)?;
    *data = rest;
    Some(head)
}

/// The last value of `field` in `message`; None when it has none or is no
/// message.
fn find(mut message: &[u8], field: u32) -> Option<Value<'_>> {
    let mut found = None;
    while !message.is_empty() {
        let tag = varint(&mut message)?;
        let value = match tag & 7 {
            0 => Value::Number(varint(&mut message)?),
            1 => Value::Bytes(take(&mut message, 8)?),
            2 => {
                let length = varint(&mut message)?;
                Value::Bytes(take(&mut message, length)?)
            }
            5 => Value::Bytes(take(&mut message, 4)?),
            _ => return None,
        };
        if tag >> 3 == u64::from(field) {
            found = Some(value);
        }
    }
    found
}

/// The bytes at `path`, one field number for each message on the way.
pub(crate) fn bytes_at<'a>(message: &'a [u8], path: &[u32]) -> Option<&'a [u8]> {
    path.iter()
        .try_fold(message, |message, &field| match find(message, field)? {
            Value::Bytes(bytes) => Some(bytes),
            Value::Number(_) => None,
        })
}

pub(crate) fn number_in(message: &[u8], field: u32) -> Option<u64> {
    match find(message, field)? {
        Value::Number(number) => Some(number),
        Value::Bytes(_) => None,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reads_what_it_writes() {
        let inner = Writer::default().number(1, 300).bytes(2, b"key");
        let message = Writer::default()
            .number(10, 7)
            .number(10, 8)
            .message(20, inner)
            .finish();
        assert_eq!(number_in(&message, 10), Some(8));
        assert_eq!(bytes_at(&message, &[20, 2]), Some(&b"key"[..]));
        assert_eq!(number_in(bytes_at(&message, &[20]).unwrap(), 1), Some(300));
        assert_eq!(bytes_at(&message, &[21, 2]), None);
        // A part that was cut off is no message.
        assert_eq!(bytes_at(&message[..message.len() - 1], &[20, 2]), None);
    }
}
