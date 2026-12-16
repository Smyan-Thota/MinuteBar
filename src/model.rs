use serde::{Deserialize, Serialize};

pub const MAX_TIMER_S: u64 = 86_399;
const MAX_TASKS: usize = 1_000;
const MAX_LAPS: usize = 500;

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct Stamp {
    pub wall_ms: u64,
    pub continuous_ms: u64,
    pub boot: String,
}

impl Stamp {
    fn elapsed(&self, now: &Self) -> u64 {
        if !self.boot.is_empty() && self.boot == now.boot {
            now.continuous_ms.saturating_sub(self.continuous_ms)
        } else {
            now.wall_ms.saturating_sub(self.wall_ms)
        }
    }
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct Task {
    pub title: String,
    pub done: bool,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
struct Countdown {
    remaining_ms: u64,
    start: Option<Stamp>,
    finished: bool,
    duration_s: u64,
}

impl Default for Countdown {
    fn default() -> Self {
        Self {
            remaining_ms: 0,
            start: None,
            finished: false,
            duration_s: 300,
        }
    }
}

impl Countdown {
    fn remaining(&self, now: &Stamp) -> u64 {
        self.remaining_ms
            .saturating_sub(self.start.as_ref().map_or(0, |start| start.elapsed(now)))
    }
}

#[derive(Clone, Debug, Default, Serialize, Deserialize)]
struct Stopwatch {
    elapsed_ms: u64,
    start: Option<Stamp>,
    laps: Vec<u64>,
}

impl Stopwatch {
    fn elapsed(&self, now: &Stamp) -> u64 {
        self.elapsed_ms
            .saturating_add(self.start.as_ref().map_or(0, |start| start.elapsed(now)))
    }
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct State {
    pub tasks: Vec<Task>,
    timer: Countdown,
    stopwatch: Stopwatch,
    pub shortcut: usize,
    pub show_clock: bool,
}

#[derive(Debug, Serialize)]
pub struct Snapshot<'a> {
    #[serde(skip_serializing_if = "Option::is_none")]
    tasks: Option<&'a [Task]>,
    timer_ms: u64,
    timer_running: bool,
    timer_finished: bool,
    duration_s: u64,
    watch_ms: u64,
    watch_running: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    laps: Option<&'a [u64]>,
    shortcut: usize,
    show_clock: bool,
}

#[derive(Debug, Deserialize)]
#[serde(tag = "action", rename_all = "snake_case")]
pub enum Action {
    Add { title: String },
    Edit { index: usize, title: String },
    Toggle { index: usize },
    Delete { index: usize },
    Move { from: usize, to: usize },
    ClearDone,
    StartTimer { seconds: u64 },
    ToggleTimer,
    ResetTimer,
    FinishTimer,
    ToggleWatch,
    Lap,
    ResetWatch,
    Shortcut { index: usize },
    ToggleMenuClock,
}

impl Default for State {
    fn default() -> Self {
        Self {
            tasks: Vec::new(),
            timer: Countdown::default(),
            stopwatch: Stopwatch::default(),
            shortcut: 1,
            show_clock: true,
        }
    }
}

impl State {
    pub fn is_valid(&self) -> bool {
        self.tasks.len() <= MAX_TASKS
            && self
                .tasks
                .iter()
                .all(|task| task_title(&task.title).is_ok())
            && (1..=MAX_TIMER_S).contains(&self.timer.duration_s)
            && self.timer.remaining_ms <= self.timer.duration_s * 1_000
            && self.stopwatch.laps.len() <= MAX_LAPS
            && self
                .stopwatch
                .laps
                .windows(2)
                .all(|pair| pair[0] <= pair[1])
            && self.shortcut <= 4
    }

    pub fn snapshot(&self, now: &Stamp, full: bool) -> Snapshot<'_> {
        Snapshot {
            tasks: full.then_some(&self.tasks),
            timer_ms: self.timer.remaining(now),
            timer_running: self.timer.start.is_some(),
            timer_finished: self.timer.finished,
            duration_s: self.timer.duration_s,
            watch_ms: self.stopwatch.elapsed(now),
            watch_running: self.stopwatch.start.is_some(),
            laps: full.then_some(&self.stopwatch.laps),
            shortcut: self.shortcut,
            show_clock: self.show_clock,
        }
    }

    pub fn apply(&mut self, action: Action, now: Stamp) -> Result<bool, &'static str> {
        match action {
            Action::Add { title } => {
                if self.tasks.len() >= MAX_TASKS {
                    return Err("The list can hold up to 1,000 tasks.");
                }
                self.tasks.push(Task {
                    title: task_title(&title)?,
                    done: false,
                });
            }
            Action::Edit { index, title } => {
                self.tasks
                    .get_mut(index)
                    .ok_or("Task no longer exists.")?
                    .title = task_title(&title)?;
            }
            Action::Toggle { index } => {
                let task = self.tasks.get_mut(index).ok_or("Task no longer exists.")?;
                task.done = !task.done;
            }
            Action::Delete { index } if index < self.tasks.len() => {
                self.tasks.remove(index);
            }
            Action::Move { from, to } if from < self.tasks.len() && to < self.tasks.len() => {
                if from == to {
                    return Ok(false);
                }
                let task = self.tasks.remove(from);
                self.tasks.insert(to, task);
            }
            Action::ClearDone => self.tasks.retain(|task| !task.done),
            Action::StartTimer { seconds } => {
                if !(1..=MAX_TIMER_S).contains(&seconds) {
                    return Err("Enter a duration from 1 second to 23:59:59.");
                }
                self.timer = Countdown {
                    duration_s: seconds,
                    remaining_ms: seconds * 1_000,
                    start: Some(now),
                    finished: false,
                };
            }
            Action::ToggleTimer => {
                if self.timer.start.is_some() {
                    let remaining = self.timer.remaining(&now);
                    if remaining == 0 {
                        return Ok(false);
                    }
                    self.timer.remaining_ms = remaining;
                    self.timer.start = None;
                } else {
                    if self.timer.remaining_ms == 0 {
                        self.timer.remaining_ms = self.timer.duration_s * 1_000;
                    }
                    self.timer.finished = false;
                    self.timer.start = Some(now);
                }
            }
            Action::ResetTimer => {
                self.timer.start = None;
                self.timer.finished = false;
                self.timer.remaining_ms = 0;
            }
            Action::FinishTimer => {
                if self.timer.start.is_none() || self.timer.remaining(&now) != 0 {
                    return Ok(false);
                }
                self.timer.start = None;
                self.timer.remaining_ms = 0;
                self.timer.finished = true;
            }
            Action::ToggleWatch => {
                if self.stopwatch.start.is_some() {
                    self.stopwatch.elapsed_ms = self.stopwatch.elapsed(&now);
                    self.stopwatch.start = None;
                } else {
                    self.stopwatch.start = Some(now);
                }
            }
            Action::Lap => {
                if self.stopwatch.start.is_none() {
                    return Err("Start the stopwatch to record a lap.");
                }
                if self.stopwatch.laps.len() >= MAX_LAPS {
                    return Err("Reset the stopwatch to record more laps.");
                }
                self.stopwatch.laps.push(self.stopwatch.elapsed(&now));
            }
            Action::ResetWatch => self.stopwatch = Stopwatch::default(),
            Action::Shortcut { index } if index <= 4 => self.shortcut = index,
            Action::ToggleMenuClock => self.show_clock = !self.show_clock,
            _ => return Err("The selected item is unavailable."),
        }
        Ok(true)
    }
}

fn task_title(title: &str) -> Result<String, &'static str> {
    let title = title.trim();
    if title.is_empty() || title.chars().count() > 500 || title.chars().any(char::is_control) {
        return Err("Enter a single-line task from 1 to 500 characters.");
    }
    Ok(title.into())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn stamp(ms: u64) -> Stamp {
        Stamp {
            wall_ms: 1_000_000 + ms,
            continuous_ms: ms,
            boot: "boot".into(),
        }
    }

    #[test]
    fn task_lifecycle_preserves_order_and_completion() {
        let mut state = State::default();
        for title in [" one ", "two", "three"] {
            state
                .apply(
                    Action::Add {
                        title: title.into(),
                    },
                    stamp(0),
                )
                .unwrap();
        }
        state
            .apply(Action::Move { from: 0, to: 2 }, stamp(0))
            .unwrap();
        state
            .apply(
                Action::Edit {
                    index: 2,
                    title: "one edited".into(),
                },
                stamp(0),
            )
            .unwrap();
        state.apply(Action::Toggle { index: 0 }, stamp(0)).unwrap();
        state.apply(Action::ClearDone, stamp(0)).unwrap();
        assert_eq!(
            state
                .tasks
                .iter()
                .map(|task| task.title.as_str())
                .collect::<Vec<_>>(),
            ["three", "one edited"]
        );
        assert!(state.apply(Action::Delete { index: 10 }, stamp(0)).is_err());
    }

    #[test]
    fn countdown_pauses_resumes_and_expires_once() {
        let mut state = State::default();
        assert!(
            state
                .apply(Action::StartTimer { seconds: 0 }, stamp(100))
                .is_err()
        );
        state
            .apply(Action::StartTimer { seconds: 10 }, stamp(100))
            .unwrap();
        state.apply(Action::ToggleTimer, stamp(1_100)).unwrap();
        assert_eq!(state.snapshot(&stamp(12_000), true).timer_ms, 9_000);
        state.apply(Action::ToggleTimer, stamp(12_000)).unwrap();
        assert!(!state.apply(Action::FinishTimer, stamp(20_999)).unwrap());
        assert!(state.apply(Action::FinishTimer, stamp(21_000)).unwrap());
        assert!(!state.apply(Action::FinishTimer, stamp(22_000)).unwrap());
        state.apply(Action::ToggleTimer, stamp(22_000)).unwrap();
        assert_eq!(state.snapshot(&stamp(22_000), true).timer_ms, 10_000);
    }

    #[test]
    fn concurrent_clocks_use_continuous_time_and_survive_serialization() {
        let start = stamp(1_000);
        let mut state = State::default();
        state
            .apply(Action::StartTimer { seconds: 60 }, start.clone())
            .unwrap();
        state.apply(Action::ToggleWatch, start).unwrap();
        let mut now = stamp(2_000);
        now.wall_ms = 1;
        state.apply(Action::Lap, now.clone()).unwrap();
        state.apply(Action::ToggleWatch, now.clone()).unwrap();
        let restored: State = serde_json::from_slice(&serde_json::to_vec(&state).unwrap()).unwrap();
        let view = restored.snapshot(&now, true);
        assert_eq!(view.laps, Some(&[1_000][..]));
        assert_eq!(view.watch_ms, 1_000);
        assert_eq!(view.timer_ms, 59_000);
        let after_reboot = Stamp {
            wall_ms: 1_061_000,
            continuous_ms: 3,
            boot: "new".into(),
        };
        assert_eq!(restored.snapshot(&after_reboot, true).timer_ms, 0);
    }
}
