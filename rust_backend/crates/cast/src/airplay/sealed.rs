//! The lock on a connection of AirPlay 2 once it is paired: blocks of up to
//! 1024 bytes, each with its length in front and a seal behind, the way
//! HomeKit has it. Until there are keys all goes through as it is.

use ring::aead::{Aad, CHACHA20_POLY1305, LessSafeKey, Nonce, UnboundKey};
use std::io;
use std::pin::Pin;
use std::task::{Context, Poll, ready};
use tokio::io::{AsyncRead, AsyncWrite, AsyncWriteExt, ReadBuf};

const BLOCK: usize = 1024;
const SEAL: usize = 16;

/// A key with the number of the message it is used for next.
pub(crate) struct Lock {
    key: LessSafeKey,
    next: u64,
}

impl Lock {
    pub(crate) fn new(key: &[u8; 32]) -> Self {
        let key = UnboundKey::new(&CHACHA20_POLY1305, key).expect("a key of 32 bytes");
        Self {
            key: LessSafeKey::new(key),
            next: 0,
        }
    }

    fn nonce(name: [u8; 8]) -> Nonce {
        let mut nonce = [0; 12];
        nonce[4..].copy_from_slice(&name);
        Nonce::assume_unique_for_key(nonce)
    }

    /// Seals `data`, whose seal follows it, and returns the number it went by.
    pub(crate) fn seal(&mut self, open: &[u8], data: &mut Vec<u8>) -> [u8; 8] {
        let name = self.next.to_le_bytes();
        self.next += 1;
        self.seal_as(name, open, data);
        name
    }

    /// For the few messages that go by a name.
    pub(crate) fn seal_as(&self, name: [u8; 8], open: &[u8], data: &mut Vec<u8>) {
        self.key
            .seal_in_place_append_tag(Self::nonce(name), Aad::from(open), data)
            .expect("a message far below the limit");
    }

    /// What `data` was before it was sealed, unless it was changed.
    pub(crate) fn open_as(&self, name: [u8; 8], open: &[u8], data: &[u8]) -> Option<Vec<u8>> {
        let mut data = data.to_vec();
        let length = self
            .key
            .open_in_place(Self::nonce(name), Aad::from(open), &mut data)
            .ok()?
            .len();
        data.truncate(length);
        Some(data)
    }

    fn open(&mut self, open: &[u8], data: &[u8]) -> Option<Vec<u8>> {
        let name = self.next.to_le_bytes();
        self.next += 1;
        self.open_as(name, open, data)
    }
}

pub(crate) struct Sealer<W> {
    pub(crate) inner: W,
    pub(crate) lock: Option<Lock>,
}

impl<W: AsyncWrite + Unpin> Sealer<W> {
    pub(crate) async fn send(&mut self, message: &[u8]) -> io::Result<()> {
        let Some(lock) = &mut self.lock else {
            self.inner.write_all(message).await?;
            return self.inner.flush().await;
        };
        let mut out = Vec::with_capacity(message.len() + 64);
        for block in message.chunks(BLOCK) {
            let length = (block.len() as u16).to_le_bytes();
            let mut block = block.to_vec();
            lock.seal(&length, &mut block);
            out.extend(length);
            out.extend(block);
        }
        self.inner.write_all(&out).await?;
        self.inner.flush().await
    }
}

pub(crate) struct Opener<R> {
    pub(crate) inner: R,
    pub(crate) lock: Option<Lock>,
    /// A block that has not come in whole.
    sealed: Vec<u8>,
    plain: Vec<u8>,
    taken: usize,
}

impl<R> Opener<R> {
    pub(crate) fn new(inner: R, lock: Option<Lock>) -> Self {
        Self {
            inner,
            lock,
            sealed: Vec::new(),
            plain: Vec::new(),
            taken: 0,
        }
    }
}

impl<R: AsyncRead + Unpin> AsyncRead for Opener<R> {
    fn poll_read(
        self: Pin<&mut Self>,
        context: &mut Context<'_>,
        out: &mut ReadBuf<'_>,
    ) -> Poll<io::Result<()>> {
        let this = self.get_mut();
        let Some(lock) = &mut this.lock else {
            return Pin::new(&mut this.inner).poll_read(context, out);
        };
        loop {
            let left = &this.plain[this.taken..];
            if !left.is_empty() {
                let length = left.len().min(out.remaining());
                out.put_slice(&left[..length]);
                this.taken += length;
                return Poll::Ready(Ok(()));
            }
            let wanted = match this.sealed[..] {
                [low, high, ..] => 2 + usize::from(u16::from_le_bytes([low, high])) + SEAL,
                _ => 2,
            };
            if this.sealed.len() == wanted && wanted > 2 {
                let (length, block) = this.sealed.split_at(2);
                this.plain = lock.open(length, block).ok_or(io::ErrorKind::InvalidData)?;
                this.taken = 0;
                this.sealed.clear();
                continue;
            }
            let mut part = [0; BLOCK];
            let length = (wanted - this.sealed.len()).min(part.len());
            let mut part = ReadBuf::new(&mut part[..length]);
            ready!(Pin::new(&mut this.inner).poll_read(context, &mut part))?;
            if part.filled().is_empty() {
                return Poll::Ready(if this.sealed.is_empty() {
                    Ok(())
                } else {
                    Err(io::ErrorKind::UnexpectedEof.into())
                });
            }
            this.sealed.extend_from_slice(part.filled());
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use tokio::io::AsyncReadExt;

    #[tokio::test]
    async fn a_long_message_goes_through_sealed_and_whole() {
        // A narrow pipe tears the blocks apart.
        let (near, far) = tokio::io::duplex(100);
        let message: Vec<u8> = (0..5_000_u32).flat_map(u32::to_le_bytes).collect();
        let sent = message.clone();
        tokio::spawn(async move {
            let lock = Some(Lock::new(&[7; 32]));
            let mut sealer = Sealer { inner: near, lock };
            sealer.send(&sent).await.unwrap();
            sealer.send(b"more").await.unwrap();
        });
        let mut read = Vec::new();
        Opener::new(far, Some(Lock::new(&[7; 32])))
            .read_to_end(&mut read)
            .await
            .unwrap();
        assert_eq!(read[..message.len()], message);
        assert_eq!(read[message.len()..], *b"more");
    }

    #[tokio::test]
    async fn a_changed_block_is_refused() {
        let mut out = Vec::new();
        let mut sealer = Sealer {
            inner: &mut out,
            lock: Some(Lock::new(&[7; 32])),
        };
        sealer.send(b"volume").await.unwrap();
        assert_eq!(out.len(), 2 + 6 + SEAL);
        for at in [2, out.len() - 1] {
            let mut wrong = out.clone();
            wrong[at] ^= 1;
            let mut opener = Opener::new(&wrong[..], Some(Lock::new(&[7; 32])));
            assert!(opener.read_to_end(&mut Vec::new()).await.is_err());
        }
        let mut opener = Opener::new(&out[..9], Some(Lock::new(&[7; 32])));
        assert!(opener.read_to_end(&mut Vec::new()).await.is_err());
    }
}
