mod model;
mod store;

use model::{Action, ClockView, Stamp, State};
use std::{
    ffi::{CStr, CString, c_char, c_int},
    os::unix::ffi::OsStrExt,
    path::Path,
    ptr,
    time::{SystemTime, UNIX_EPOCH},
};
use store::Store;

struct Clock {
    boot: String,
    numerator: u64,
    denominator: u64,
}

#[repr(C)]
struct Timebase {
    numerator: u32,
    denominator: u32,
}

unsafe extern "C" {
    fn mb_run(smoke: bool) -> c_int;
    fn mach_timebase_info(info: *mut Timebase) -> c_int;
    fn mach_continuous_time() -> u64;
}

impl Clock {
    fn new() -> Self {
        let mut bytes = [0_u8; 128];
        let mut len = bytes.len();
        let mut timebase = Timebase {
            numerator: 1,
            denominator: 1,
        };
        // The buffers stay live for the synchronous calls and the sysctl writes at most len bytes.
        let boot = unsafe {
            let status = libc::sysctlbyname(
                c"kern.bootsessionuuid".as_ptr(),
                bytes.as_mut_ptr().cast(),
                &mut len,
                ptr::null_mut(),
                0,
            );
            if status == 0 {
                CStr::from_bytes_until_nul(&bytes).map_or_else(
                    |_| String::new(),
                    |value| value.to_string_lossy().into_owned(),
                )
            } else {
                String::new()
            }
        };
        unsafe { mach_timebase_info(&mut timebase) };
        Self {
            boot,
            numerator: timebase.numerator.into(),
            denominator: u64::from(timebase.denominator).max(1),
        }
    }

    fn now(&self) -> Stamp {
        let ticks = u128::from(unsafe { mach_continuous_time() });
        Stamp {
            wall_ms: SystemTime::now()
                .duration_since(UNIX_EPOCH)
                .unwrap_or_default()
                .as_millis() as u64,
            continuous_ms: (ticks * u128::from(self.numerator)
                / u128::from(self.denominator)
                / 1_000_000) as u64,
            boot: self.boot.clone(),
        }
    }
}

struct Engine {
    store: Store,
    state: State,
    clock: Clock,
}

fn json(value: &impl serde::Serialize) -> *mut c_char {
    // JSON escapes interior NULs and serializing these response types cannot fail.
    CString::new(serde_json::to_vec(value).expect("serialize engine response"))
        .expect("JSON contains no raw NULs")
        .into_raw()
}

#[unsafe(no_mangle)]
unsafe extern "C" fn mb_open(path: *const c_char, error: *mut *mut c_char) -> *mut Engine {
    let bytes = unsafe { CStr::from_ptr(path) }.to_bytes();
    match Store::open(Path::new(std::ffi::OsStr::from_bytes(bytes))) {
        Ok((store, state)) => Box::into_raw(Box::new(Engine {
            store,
            state,
            clock: Clock::new(),
        })),
        Err(reason) => {
            unsafe { *error = json(&reason.to_string()) };
            ptr::null_mut()
        }
    }
}

#[unsafe(no_mangle)]
unsafe extern "C" fn mb_clocks(engine: *const Engine) -> ClockView {
    let engine = unsafe { &*engine };
    engine.state.clocks(&engine.clock.now())
}

#[unsafe(no_mangle)]
unsafe extern "C" fn mb_lists(engine: *const Engine) -> *mut c_char {
    let engine = unsafe { &*engine };
    json(&engine.state.lists())
}

#[unsafe(no_mangle)]
unsafe extern "C" fn mb_status(engine: *const Engine) -> *mut c_char {
    let engine = unsafe { &*engine };
    json(&engine.state.status())
}

#[unsafe(no_mangle)]
unsafe extern "C" fn mb_apply(engine: *mut Engine, payload: *const c_char) -> *mut c_char {
    let engine = unsafe { &mut *engine };
    let result = (|| {
        let action =
            serde_json::from_slice::<Action>(unsafe { CStr::from_ptr(payload) }.to_bytes())
                .map_err(|error| error.to_string())?;
        let mut updated = engine.state.clone();
        let changed = updated
            .apply(action, engine.clock.now())
            .map_err(str::to_owned)?;
        if changed {
            engine
                .store
                .save(&updated)
                .map_err(|error| format!("Could not save changes. {error}"))?;
            engine.state = updated;
        }
        Ok::<_, String>(changed)
    })();
    match result {
        Ok(changed) => json(&serde_json::json!({ "changed": changed })),
        Err(error) => json(&serde_json::json!({ "error": error })),
    }
}

#[unsafe(no_mangle)]
unsafe extern "C" fn mb_free(value: *mut c_char) {
    unsafe { drop(CString::from_raw(value)) };
}

#[unsafe(no_mangle)]
unsafe extern "C" fn mb_close(engine: *mut Engine) {
    unsafe { drop(Box::from_raw(engine)) };
}

fn main() -> std::process::ExitCode {
    let smoke = std::env::args_os()
        .nth(1)
        .is_some_and(|arg| arg == "--smoke");
    std::process::ExitCode::from(unsafe { mb_run(smoke) } as u8)
}
