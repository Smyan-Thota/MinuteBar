use crate::model::State;
use serde::{Deserialize, Serialize};
use std::{
    fs::{self, File, OpenOptions},
    io::{self, Read, Write},
    os::{fd::AsRawFd, unix::fs::OpenOptionsExt},
    path::{Path, PathBuf},
};

const SCHEMA: u32 = 1;
const MAX_FILE_BYTES: u64 = 8 * 1024 * 1024;

#[derive(Serialize, Deserialize)]
struct Saved<T> {
    schema: u32,
    state: T,
}

pub struct Store {
    directory: PathBuf,
    _lock: File,
}

impl Store {
    pub fn open(directory: &Path) -> io::Result<(Self, State)> {
        fs::create_dir_all(directory)?;
        let lock = OpenOptions::new()
            .write(true)
            .create(true)
            .truncate(false)
            .mode(0o600)
            .open(directory.join("session.lock"))?;
        // The lock remains owned by this process until the descriptor closes.
        if unsafe { libc::flock(lock.as_raw_fd(), libc::LOCK_EX | libc::LOCK_NB) } != 0 {
            let error = io::Error::last_os_error();
            return Err(if error.kind() == io::ErrorKind::WouldBlock {
                io::Error::new(error.kind(), "MinuteBar is already running.")
            } else {
                error
            });
        }
        let store = Self {
            directory: directory.to_owned(),
            _lock: lock,
        };
        let state = store.read()?;
        Ok((store, state))
    }

    fn read(&self) -> io::Result<State> {
        let file = match File::open(self.directory.join("state.json")) {
            Ok(file) => file,
            Err(error) if error.kind() == io::ErrorKind::NotFound => return Ok(State::default()),
            Err(error) => return Err(error),
        };
        let mut bytes = Vec::new();
        file.take(MAX_FILE_BYTES + 1).read_to_end(&mut bytes)?;
        if bytes.len() as u64 > MAX_FILE_BYTES {
            return Err(io::Error::new(
                io::ErrorKind::InvalidData,
                "The saved data exceeds the size limit.",
            ));
        }
        let saved: Saved<State> = serde_json::from_slice(&bytes)?;
        if saved.schema != SCHEMA || !saved.state.is_valid() {
            return Err(io::Error::new(
                io::ErrorKind::InvalidData,
                "The saved data uses an unsupported version or contains invalid values.",
            ));
        }
        Ok(saved.state)
    }

    pub fn save(&self, state: &State) -> io::Result<()> {
        // The single-writer lock protects the staging path. A new inode keeps any
        // previous complete save intact until the final same-directory rename.
        let pending = self.directory.join("state.pending");
        match fs::remove_file(&pending) {
            Ok(()) => (),
            Err(error) if error.kind() == io::ErrorKind::NotFound => (),
            Err(error) => return Err(error),
        }
        let bytes = serde_json::to_vec(&Saved {
            schema: SCHEMA,
            state,
        })?;
        let mut file = OpenOptions::new()
            .write(true)
            .create_new(true)
            .mode(0o600)
            .open(&pending)?;
        file.write_all(&bytes)?;
        file.sync_all()?;
        fs::rename(pending, self.directory.join("state.json"))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::model::{Action, Stamp};
    use std::time::{SystemTime, UNIX_EPOCH};

    #[test]
    fn saves_round_trip_and_preserves_corruption() {
        let nonce = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let directory =
            std::env::temp_dir().join(format!("minutebar-{}-{nonce}", std::process::id()));
        let (store, mut state) = Store::open(&directory).unwrap();
        assert!(
            matches!(Store::open(&directory), Err(error) if error.kind() == io::ErrorKind::WouldBlock)
        );
        state
            .apply(
                Action::Add {
                    title: "Test task".into(),
                },
                Stamp {
                    wall_ms: 0,
                    continuous_ms: 0,
                    boot: String::new(),
                },
            )
            .unwrap();
        store.save(&state).unwrap();
        drop(store);
        let (store, state) = Store::open(&directory).unwrap();
        assert_eq!(state.tasks[0].title, "Test task");
        drop(store);
        let path = directory.join("state.json");
        fs::write(&path, b"bad data").unwrap();
        assert!(Store::open(&directory).is_err());
        assert_eq!(fs::read(&path).unwrap(), b"bad data");
        fs::remove_dir_all(directory).unwrap();
    }
}
