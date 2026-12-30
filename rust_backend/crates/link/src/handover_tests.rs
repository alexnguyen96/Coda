use super::*;
use std::path::PathBuf;

struct Files(tempfile::TempDir);

impl Files {
    fn new() -> Self {
        Self(tempfile::tempdir().unwrap())
    }

    fn path(&self, name: &str) -> PathBuf {
        self.0.path().join(name)
    }

    fn seal(&self, public: &Value, token: &str) -> BridgeResult {
        seal(&json!({
            "public": public,
            "token": token,
            "input": self.path("plain"),
            "output": self.path("sealed"),
        }))
    }

    fn open(&self, private: &Value, token: &str) -> BridgeResult {
        open(&json!({
            "private": private,
            "token": token,
            "input": self.path("sealed"),
            "output": self.path("opened"),
        }))
    }
}

fn token() -> String {
    encode(&random::<32>().unwrap())
}

#[test]
fn only_the_phone_with_the_code_opens_the_file() {
    let files = Files::new();
    let (receiver, other, token) = (keys().unwrap(), keys().unwrap(), token());
    fs::write(files.path("plain"), b"sign-ins").unwrap();
    files.seal(&receiver["public"], &token).unwrap();
    let sealed = fs::read(files.path("sealed")).unwrap();
    assert!(!sealed.windows(8).any(|part| part == b"sign-ins"));

    files.open(&receiver["private"], &token).unwrap();
    assert_eq!(fs::read(files.path("opened")).unwrap(), b"sign-ins");

    fs::remove_file(files.path("opened")).unwrap();
    assert!(files.open(&other["private"], &token).is_err());
    assert!(files.open(&receiver["private"], &self::token()).is_err());
    assert!(!files.path("opened").exists());
}

#[test]
fn a_changed_file_is_refused() {
    let files = Files::new();
    let (receiver, token) = (keys().unwrap(), token());
    fs::write(files.path("plain"), b"sign-ins").unwrap();
    files.seal(&receiver["public"], &token).unwrap();
    let sealed = fs::read(files.path("sealed")).unwrap();
    // The sender's key, the nonce, the box and its seal, and a cut file.
    for at in [0, 32, HEAD_BYTES, sealed.len() - 1] {
        let mut changed = sealed.clone();
        changed[at] ^= 1;
        fs::write(files.path("sealed"), changed).unwrap();
        assert!(files.open(&receiver["private"], &token).is_err(), "{at}");
    }
    for length in [0, 31, HEAD_BYTES, sealed.len() - 1] {
        fs::write(files.path("sealed"), &sealed[..length]).unwrap();
        assert!(
            files.open(&receiver["private"], &token).is_err(),
            "{length}"
        );
    }
}

#[test]
fn two_seals_of_one_file_differ() {
    let files = Files::new();
    let (receiver, token) = (keys().unwrap(), token());
    fs::write(files.path("plain"), b"sign-ins").unwrap();
    files.seal(&receiver["public"], &token).unwrap();
    let first = fs::read(files.path("sealed")).unwrap();
    files.seal(&receiver["public"], &token).unwrap();
    assert_ne!(first, fs::read(files.path("sealed")).unwrap());
}

#[test]
fn a_key_everybody_knows_is_refused() {
    let files = Files::new();
    fs::write(files.path("plain"), b"sign-ins").unwrap();
    for bad in [encode(&[0; 32]), "short".to_owned(), String::new()] {
        assert!(files.seal(&json!(bad), &token()).is_err());
        assert!(!files.path("sealed").exists());
    }
}
