use crate::model::State;
use serde::{Deserialize, Serialize};
use std::{
    fs::{self, File, OpenOptions},
    io::{self, Read, Write},
    os::{fd::AsRawFd, unix::fs::OpenOptionsExt},
    path::{Path, PathBuf},
};

const SCHEMA: u32 = 2;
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
        let mut saved: Saved<State> = serde_json::from_slice(&bytes)?;
        if saved.schema == 1 {
            saved.state.migrate_v1();
        }
        if !matches!(saved.schema, 1 | SCHEMA) || !saved.state.is_valid() {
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
    fn opens_v1_tasks_and_standalone_clocks_then_saves_stable_ids() {
        let nonce = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let directory =
            std::env::temp_dir().join(format!("minutebar-v1-{}-{nonce}", std::process::id()));
        fs::create_dir(&directory).unwrap();
        fs::write(
            directory.join("state.json"),
            br#"{
            "schema": 1,
            "state": {
                "tasks": [{"title":"First","done":true},{"title":"Next","done":false}],
                "timer":{"remaining_ms":21500,"start":null,"finished":false,"duration_s":60},
                "stopwatch":{"elapsed_ms":1200,"start":null,"laps":[1200]},
                "shortcut":2,"show_clock":false
            }
        }"#,
        )
        .unwrap();
        let (store, mut state) = Store::open(&directory).unwrap();
        let now = Stamp {
            wall_ms: 100,
            continuous_ms: 100,
            boot: "boot".into(),
        };
        assert_eq!(state.tasks[0].id, 1);
        assert_eq!(state.tasks[1].id, 2);
        let before = serde_json::to_value(state.status()).unwrap();
        assert_eq!(before["focus"]["title"], "Next");
        assert!(before["timer_task"].is_null() && before["watch_task"].is_null());
        state
            .apply(
                Action::Add {
                    title: "New".into(),
                },
                now,
            )
            .unwrap();
        assert_eq!(state.tasks[2].id, 3);
        store.save(&state).unwrap();
        drop(store);
        let (_, restored) = Store::open(&directory).unwrap();
        assert_eq!(
            restored
                .tasks
                .iter()
                .map(|task| task.id)
                .collect::<Vec<_>>(),
            [1, 2, 3]
        );
        fs::remove_dir_all(directory).unwrap();
    }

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
