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
    #[serde(default)]
    pub id: u64,
    #[serde(default)]
    timer_ms: u64,
    #[serde(default)]
    watch_ms: u64,
    pub title: String,
    pub done: bool,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
struct Countdown {
    #[serde(default)]
    task_id: Option<u64>,
    remaining_ms: u64,
    start: Option<Stamp>,
    finished: bool,
    duration_s: u64,
}

impl Default for Countdown {
    fn default() -> Self {
        Self {
            task_id: None,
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
    #[serde(default)]
    task_id: Option<u64>,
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
    #[serde(default = "first_task_id")]
    next_task_id: u64,
    #[serde(default)]
    focus_id: Option<u64>,
    #[serde(default = "default_show_task")]
    show_task: bool,
}

fn first_task_id() -> u64 {
    1
}
fn default_show_task() -> bool {
    true
}

#[derive(Debug)]
#[repr(C)]
pub struct ClockView {
    timer_ms: u64,
    duration_s: u64,
    watch_ms: u64,
    shortcut: usize,
    timer_running: bool,
    timer_finished: bool,
    watch_running: bool,
    show_clock: bool,
    watch_started: bool,
}

#[derive(Serialize)]
pub struct Lists<'a> {
    tasks: &'a [Task],
    laps: &'a [u64],
}

#[derive(Serialize)]
pub struct Status<'a> {
    focus: Option<&'a Task>,
    pinned_id: Option<u64>,
    timer_task: Option<&'a Task>,
    watch_task: Option<&'a Task>,
    show_task: bool,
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
    Focus { task_id: u64 },
    ToggleMenuTask,
    StartTimer { seconds: u64, task_id: Option<u64> },
    ToggleTimer,
    ResetTimer,
    FinishTimer,
    StartWatch { task_id: Option<u64> },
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
            next_task_id: first_task_id(),
            focus_id: None,
            show_task: default_show_task(),
        }
    }
}

impl State {
    pub fn migrate_v1(&mut self) {
        for (i, task) in self.tasks.iter_mut().enumerate() {
            task.id = i as u64 + 1;
        }
        self.next_task_id = self.tasks.len() as u64 + 1;
    }

    fn task(&self, id: Option<u64>) -> Option<&Task> {
        self.tasks.iter().find(|task| Some(task.id) == id)
    }

    fn ensure_task_available(
        &self,
        id: Option<u64>,
        other_running: Option<u64>,
    ) -> Result<(), &'static str> {
        if let Some(id) = id {
            if self.task(Some(id)).is_none() {
                return Err("That task no longer exists.");
            }
            if Some(id) == other_running {
                return Err("Pause the other clock before timing this task.");
            }
        }
        Ok(())
    }

    fn record_timer(&mut self, now: &Stamp) {
        let used = self.timer.remaining_ms - self.timer.remaining(now);
        if let Some(task) = self
            .tasks
            .iter_mut()
            .find(|task| Some(task.id) == self.timer.task_id)
        {
            task.timer_ms = task.timer_ms.saturating_add(used);
        }
    }

    fn record_watch(&mut self, now: &Stamp) {
        let used = self.stopwatch.elapsed(now) - self.stopwatch.elapsed_ms;
        if let Some(task) = self
            .tasks
            .iter_mut()
            .find(|task| Some(task.id) == self.stopwatch.task_id)
        {
            task.watch_ms = task.watch_ms.saturating_add(used);
        }
    }

    pub fn status(&self) -> Status<'_> {
        Status {
            focus: self
                .task(self.focus_id)
                .filter(|task| !task.done)
                .or_else(|| self.tasks.iter().find(|task| !task.done)),
            pinned_id: self.focus_id,
            timer_task: self.task(self.timer.task_id),
            watch_task: self.task(self.stopwatch.task_id),
            show_task: self.show_task,
        }
    }

    pub fn is_valid(&self) -> bool {
        let ids: std::collections::HashSet<_> = self.tasks.iter().map(|task| task.id).collect();
        self.tasks.len() <= MAX_TASKS
            && ids.len() == self.tasks.len()
            && self
                .tasks
                .iter()
                .all(|task| task.id > 0 && task.id < self.next_task_id)
            && [self.focus_id, self.timer.task_id, self.stopwatch.task_id]
                .into_iter()
                .flatten()
                .all(|id| ids.contains(&id))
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

    pub fn clocks(&self, now: &Stamp) -> ClockView {
        ClockView {
            timer_ms: self.timer.remaining(now),
            duration_s: self.timer.duration_s,
            watch_ms: self.stopwatch.elapsed(now),
            shortcut: self.shortcut,
            timer_running: self.timer.start.is_some(),
            timer_finished: self.timer.finished,
            watch_running: self.stopwatch.start.is_some(),
            show_clock: self.show_clock,
            watch_started: self.stopwatch.start.is_some()
                || self.stopwatch.elapsed_ms > 0
                || !self.stopwatch.laps.is_empty(),
        }
    }

    pub fn lists(&self) -> Lists<'_> {
        Lists {
            tasks: &self.tasks,
            laps: &self.stopwatch.laps,
        }
    }

    pub fn apply(&mut self, action: Action, now: Stamp) -> Result<bool, &'static str> {
        match action {
            Action::Add { title } => {
                if self.tasks.len() >= MAX_TASKS {
                    return Err("The list can hold up to 1,000 tasks.");
                }
                let title = task_title(&title)?;
                let id = self.next_task_id;
                self.next_task_id = id.checked_add(1).ok_or("No more task IDs are available.")?;
                self.tasks.push(Task {
                    id,
                    title,
                    done: false,
                    timer_ms: 0,
                    watch_ms: 0,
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
                if task.done && self.focus_id == Some(task.id) {
                    self.focus_id = None;
                }
            }
            Action::Delete { index } if index < self.tasks.len() => {
                let id = Some(self.tasks[index].id);
                if id == self.timer.task_id || id == self.stopwatch.task_id {
                    return Err("Reset the task’s clock before deleting it.");
                }
                if self.focus_id == id {
                    self.focus_id = None;
                }
                self.tasks.remove(index);
            }
            Action::Move { from, to } if from < self.tasks.len() && to < self.tasks.len() => {
                if from == to {
                    return Ok(false);
                }
                let task = self.tasks.remove(from);
                self.tasks.insert(to, task);
            }
            Action::ClearDone => self.tasks.retain(|task| {
                !task.done
                    || Some(task.id) == self.timer.task_id
                    || Some(task.id) == self.stopwatch.task_id
            }),
            Action::Focus { task_id } => {
                if self.focus_id == Some(task_id) {
                    self.focus_id = None;
                } else if self.task(Some(task_id)).is_some_and(|task| !task.done) {
                    self.focus_id = Some(task_id);
                } else {
                    return Err("Choose an open task.");
                }
            }
            Action::ToggleMenuTask => self.show_task = !self.show_task,
            Action::StartTimer { seconds, task_id } => {
                if !(1..=MAX_TIMER_S).contains(&seconds) {
                    return Err("Enter a duration from 1 second to 23:59:59.");
                }
                let other_running = self.stopwatch.start.as_ref().and(self.stopwatch.task_id);
                self.ensure_task_available(task_id, other_running)?;
                self.record_timer(&now);
                self.timer = Countdown {
                    task_id,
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
                    self.record_timer(&now);
                    self.timer.remaining_ms = remaining;
                    self.timer.start = None;
                } else {
                    let other_running = self.stopwatch.start.as_ref().and(self.stopwatch.task_id);
                    self.ensure_task_available(self.timer.task_id, other_running)?;
                    if self.timer.remaining_ms == 0 {
                        self.timer.remaining_ms = self.timer.duration_s * 1_000;
                    }
                    self.timer.finished = false;
                    self.timer.start = Some(now);
                }
            }
            Action::ResetTimer => {
                self.record_timer(&now);
                self.timer = Countdown {
                    duration_s: self.timer.duration_s,
                    ..Countdown::default()
                };
            }
            Action::FinishTimer => {
                if self.timer.start.is_none() || self.timer.remaining(&now) != 0 {
                    return Ok(false);
                }
                self.record_timer(&now);
                self.timer.start = None;
                self.timer.remaining_ms = 0;
                self.timer.finished = true;
            }
            Action::StartWatch { task_id } => {
                let other_running = self
                    .timer
                    .start
                    .as_ref()
                    .filter(|_| self.timer.remaining(&now) != 0)
                    .and(self.timer.task_id);
                self.ensure_task_available(task_id, other_running)?;
                if self.stopwatch.start.is_some()
                    || self.stopwatch.elapsed_ms != 0
                    || !self.stopwatch.laps.is_empty()
                {
                    return Err("Reset the stopwatch before starting a new session.");
                }
                self.stopwatch = Stopwatch {
                    start: Some(now),
                    task_id,
                    ..Stopwatch::default()
                };
            }
            Action::ToggleWatch => {
                if self.stopwatch.start.is_some() {
                    self.record_watch(&now);
                    self.stopwatch.elapsed_ms = self.stopwatch.elapsed(&now);
                    self.stopwatch.start = None;
                } else {
                    let other_running = self
                        .timer
                        .start
                        .as_ref()
                        .filter(|_| self.timer.remaining(&now) != 0)
                        .and(self.timer.task_id);
                    self.ensure_task_available(self.stopwatch.task_id, other_running)?;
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
            Action::ResetWatch => {
                self.record_watch(&now);
                self.stopwatch = Stopwatch::default();
            }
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
                .apply(
                    Action::StartTimer {
                        seconds: 0,
                        task_id: None
                    },
                    stamp(100)
                )
                .is_err()
        );
        state
            .apply(
                Action::StartTimer {
                    seconds: 10,
                    task_id: None,
                },
                stamp(100),
            )
            .unwrap();
        state.apply(Action::ToggleTimer, stamp(1_100)).unwrap();
        assert_eq!(state.clocks(&stamp(12_000)).timer_ms, 9_000);
        state.apply(Action::ToggleTimer, stamp(12_000)).unwrap();
        assert!(!state.apply(Action::FinishTimer, stamp(20_999)).unwrap());
        assert!(state.apply(Action::FinishTimer, stamp(21_000)).unwrap());
        assert!(!state.apply(Action::FinishTimer, stamp(22_000)).unwrap());
        state.apply(Action::ToggleTimer, stamp(22_000)).unwrap();
        assert_eq!(state.clocks(&stamp(22_000)).timer_ms, 10_000);
    }

    #[test]
    fn linked_clocks_credit_only_running_spans_and_follow_stable_task_ids() {
        let mut state = State::default();
        for title in ["First", "Second"] {
            state
                .apply(
                    Action::Add {
                        title: title.into(),
                    },
                    stamp(0),
                )
                .unwrap();
        }
        let first = state.tasks[0].id;
        let second = state.tasks[1].id;
        state
            .apply(Action::Focus { task_id: second }, stamp(0))
            .unwrap();
        assert_eq!(state.status().focus.unwrap().id, second);
        state
            .apply(
                Action::StartTimer {
                    seconds: 5,
                    task_id: Some(first),
                },
                stamp(0),
            )
            .unwrap();
        assert!(
            state
                .apply(
                    Action::StartWatch {
                        task_id: Some(first)
                    },
                    stamp(0)
                )
                .is_err()
        );
        state
            .apply(
                Action::StartWatch {
                    task_id: Some(second),
                },
                stamp(0),
            )
            .unwrap();
        state
            .apply(Action::Move { from: 0, to: 1 }, stamp(100))
            .unwrap();
        state
            .apply(
                Action::Edit {
                    index: 1,
                    title: "Renamed".into(),
                },
                stamp(100),
            )
            .unwrap();
        state
            .apply(Action::Toggle { index: 0 }, stamp(100))
            .unwrap();
        assert_eq!(state.status().focus.unwrap().id, first);
        assert_eq!(state.status().timer_task.unwrap().title, "Renamed");
        assert!(
            state
                .apply(Action::Delete { index: 0 }, stamp(100))
                .is_err()
        );
        state.apply(Action::ClearDone, stamp(100)).unwrap();
        assert_eq!(state.tasks.len(), 2);
        state.apply(Action::ToggleTimer, stamp(2_000)).unwrap();
        state.apply(Action::ToggleWatch, stamp(2_000)).unwrap();
        assert_eq!(state.tasks[1].timer_ms, 2_000);
        assert_eq!(state.tasks[0].watch_ms, 2_000);
        state.apply(Action::ToggleTimer, stamp(10_000)).unwrap();
        state.apply(Action::ToggleWatch, stamp(10_000)).unwrap();
        assert!(state.apply(Action::FinishTimer, stamp(14_000)).unwrap());
        assert!(!state.apply(Action::FinishTimer, stamp(14_000)).unwrap());
        state.apply(Action::ResetWatch, stamp(14_000)).unwrap();
        state.apply(Action::ResetTimer, stamp(14_000)).unwrap();
        assert_eq!(state.tasks[1].timer_ms, 5_000);
        assert_eq!(state.tasks[0].watch_ms, 6_000);
        state.apply(Action::ClearDone, stamp(14_000)).unwrap();
        assert_eq!(state.tasks[0].id, first);
    }

    #[test]
    fn replacing_countdown_credits_old_task_before_switching() {
        let mut state = State::default();
        state
            .apply(
                Action::Add {
                    title: "First".into(),
                },
                stamp(0),
            )
            .unwrap();
        let id = state.tasks[0].id;
        state
            .apply(
                Action::StartTimer {
                    seconds: 5,
                    task_id: Some(id),
                },
                stamp(0),
            )
            .unwrap();
        state
            .apply(
                Action::StartTimer {
                    seconds: 60,
                    task_id: None,
                },
                stamp(1_250),
            )
            .unwrap();
        state.apply(Action::ResetTimer, stamp(10_000)).unwrap();
        assert_eq!(state.tasks[0].timer_ms, 1_250);
    }

    #[test]
    fn concurrent_clocks_use_continuous_time_and_survive_serialization() {
        let start = stamp(1_000);
        let mut state = State::default();
        state
            .apply(
                Action::StartTimer {
                    seconds: 60,
                    task_id: None,
                },
                start.clone(),
            )
            .unwrap();
        state.apply(Action::ToggleWatch, start).unwrap();
        let mut now = stamp(2_000);
        now.wall_ms = 1;
        state.apply(Action::Lap, now.clone()).unwrap();
        state.apply(Action::ToggleWatch, now.clone()).unwrap();
        let restored: State = serde_json::from_slice(&serde_json::to_vec(&state).unwrap()).unwrap();
        let view = restored.clocks(&now);
        assert_eq!(restored.lists().laps, &[1_000]);
        assert_eq!(view.watch_ms, 1_000);
        assert_eq!(view.timer_ms, 59_000);
        let after_reboot = Stamp {
            wall_ms: 1_061_000,
            continuous_ms: 3,
            boot: "new".into(),
        };
        assert_eq!(restored.clocks(&after_reboot).timer_ms, 0);
    }
}
