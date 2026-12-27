// Generic lid-open display wake helper for Denial Mobile / tablet / clamshell Linux devices.
//
// Denial Mobile intentionally skips automatic panel power-on after suspend resume and
// treats SW_LID transitions as multi-display topology rescans only. This lightweight
// daemon watches the host's SW_LID input device (e.g., folio Hall sensor or laptop lid
// switch) and injects a single KEY_POWER wake tap via uinput ONLY when all internal
// panels (DSI/eDP) report DPMS Off.

use std::ffi::{c_int, c_ulong, c_void};
use std::fs::{self, File, OpenOptions};
use std::io::Read;
use std::os::fd::AsRawFd;
use std::os::unix::fs::OpenOptionsExt;
use std::path::{Path, PathBuf};
use std::thread;
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

const EV_SYN: u16 = 0x00;
const EV_KEY: u16 = 0x01;
const EV_SW: u16 = 0x05;
const SYN_REPORT: u16 = 0x00;
const KEY_POWER: u16 = 116;
const SW_LID: u16 = 0x00;

const EVIOCGSW_8: c_ulong = 0x8008_451b;
const EVIOCGBIT_SW_8: c_ulong = 0x8008_4525;

const UI_DEV_CREATE: c_ulong = 0x5501;
const UI_DEV_DESTROY: c_ulong = 0x5502;
const UI_DEV_SETUP: c_ulong = 0x405c_5503;
const UI_SET_EVBIT: c_ulong = 0x4004_5564;
const UI_SET_KEYBIT: c_ulong = 0x4004_5565;

const BUS_VIRTUAL: u16 = 0x06;
const O_NONBLOCK: c_int = 0o4000;

#[repr(C)]
#[derive(Clone, Copy)]
struct InputId {
    bustype: u16,
    vendor: u16,
    product: u16,
    version: u16,
}

#[repr(C)]
struct UinputSetup {
    id: InputId,
    name: [u8; 80],
    ff_effects_max: u32,
}

#[repr(C)]
#[derive(Clone, Copy, Default)]
struct InputEvent {
    tv_sec: isize,
    tv_usec: isize,
    ev_type: u16,
    code: u16,
    value: i32,
}

unsafe extern "C" {
    fn ioctl(fd: c_int, request: c_ulong, ...) -> c_int;
    fn write(fd: c_int, buf: *const c_void, count: usize) -> isize;
}

struct UinputGuard(File);

impl Drop for UinputGuard {
    fn drop(&mut self) {
        unsafe {
            let _ = ioctl(self.0.as_raw_fd(), UI_DEV_DESTROY);
        }
    }
}

fn find_lid_device() -> Option<(PathBuf, String)> {
    let mut entries: Vec<PathBuf> = fs::read_dir("/sys/class/input")
        .ok()?
        .filter_map(|e| e.ok().map(|e| e.path()))
        .filter(|p| {
            p.file_name()
                .and_then(|n| n.to_str())
                .is_some_and(|n| n.starts_with("event"))
        })
        .collect();
    entries.sort();

    let mut fallback = None;

    for entry in entries {
        let Some(ev_name) = entry.file_name().and_then(|n| n.to_str()) else {
            continue;
        };
        let dev_path = PathBuf::from("/dev/input").join(ev_name);
        let Ok(file) = File::open(&dev_path) else {
            continue;
        };
        let mut sw_bits = [0u8; 8];
        let rc = unsafe { ioctl(file.as_raw_fd(), EVIOCGBIT_SW_8, sw_bits.as_mut_ptr()) };
        if rc < 0 || (sw_bits[0] & 1) == 0 {
            continue;
        }
        let name = fs::read_to_string(entry.join("device/name"))
            .map(|s| s.trim().to_string())
            .unwrap_or_else(|_| ev_name.to_string());
        let is_virtual = fs::canonicalize(&entry)
            .map(|p| p.to_string_lossy().contains("/devices/virtual/"))
            .unwrap_or(false);
        if !is_virtual {
            return Some((dev_path, name));
        }
        if fallback.is_none() {
            fallback = Some((dev_path, name));
        }
    }
    fallback
}

fn create_uinput_power_key() -> Result<UinputGuard, String> {
    let file = OpenOptions::new()
        .write(true)
        .custom_flags(O_NONBLOCK)
        .open("/dev/uinput")
        .map_err(|e| format!("open /dev/uinput: {e}"))?;
    let fd = file.as_raw_fd();

    unsafe {
        if ioctl(fd, UI_SET_EVBIT, EV_KEY as c_int) < 0 {
            return Err(format!(
                "UI_SET_EVBIT failed: {}",
                std::io::Error::last_os_error()
            ));
        }
        if ioctl(fd, UI_SET_KEYBIT, KEY_POWER as c_int) < 0 {
            return Err(format!(
                "UI_SET_KEYBIT failed: {}",
                std::io::Error::last_os_error()
            ));
        }
        let mut name = [0u8; 80];
        let label = b"Denial Lid Wake";
        name[..label.len()].copy_from_slice(label);
        let setup = UinputSetup {
            id: InputId {
                bustype: BUS_VIRTUAL,
                vendor: 0x1d6b,
                product: 0x0104,
                version: 1,
            },
            name,
            ff_effects_max: 0,
        };
        if ioctl(fd, UI_DEV_SETUP, &setup as *const UinputSetup) < 0 {
            return Err(format!(
                "UI_DEV_SETUP failed: {}",
                std::io::Error::last_os_error()
            ));
        }
        if ioctl(fd, UI_DEV_CREATE) < 0 {
            return Err(format!(
                "UI_DEV_CREATE failed: {}",
                std::io::Error::last_os_error()
            ));
        }
    }
    Ok(UinputGuard(file))
}

fn write_event(fd: c_int, ev_type: u16, code: u16, value: i32) {
    let dur = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default();
    let ev = InputEvent {
        tv_sec: dur.as_secs() as isize,
        tv_usec: dur.subsec_micros() as isize,
        ev_type,
        code,
        value,
    };
    unsafe {
        let _ = write(
            fd,
            (&ev as *const InputEvent).cast::<c_void>(),
            std::mem::size_of::<InputEvent>(),
        );
    }
}

fn emit_power_tap(uinput: &UinputGuard) {
    let fd = uinput.0.as_raw_fd();
    write_event(fd, EV_KEY, KEY_POWER, 1);
    write_event(fd, EV_SYN, SYN_REPORT, 0);
    thread::sleep(Duration::from_millis(50));
    write_event(fd, EV_KEY, KEY_POWER, 0);
    write_event(fd, EV_SYN, SYN_REPORT, 0);
}

fn internal_panels_off() -> (bool, String) {
    let Ok(rd) = fs::read_dir("/sys/class/drm") else {
        return (false, "unavailable".to_string());
    };
    let mut entries: Vec<PathBuf> = rd
        .filter_map(|e| e.ok().map(|e| e.path()))
        .filter(|p| {
            p.file_name().and_then(|n| n.to_str()).is_some_and(|n| {
                n.starts_with("card") && (n.contains("-DSI-") || n.contains("-eDP-"))
            })
        })
        .collect();
    entries.sort();

    let mut saw_any = false;
    let mut states = Vec::new();
    for entry in entries {
        if let Ok(state) = fs::read_to_string(entry.join("dpms")) {
            let trimmed = state.trim().to_string();
            let name = entry
                .file_name()
                .and_then(|n| n.to_str())
                .unwrap_or("panel");
            saw_any = true;
            let is_off = trimmed == "Off";
            states.push(format!("{name}={trimmed}"));
            if !is_off {
                return (false, states.join(","));
            }
        }
    }
    (saw_any, if states.is_empty() { "none".to_string() } else { states.join(",") })
}

fn wait_user_slice_thawed(timeout: Duration) {
    let freeze_path = Path::new("/sys/fs/cgroup/user.slice/cgroup.freeze");
    let deadline = Instant::now() + timeout;
    while Instant::now() < deadline {
        match fs::read_to_string(freeze_path) {
            Ok(s) if s.trim() == "0" => return,
            Err(_) => return,
            Ok(_) => thread::sleep(Duration::from_millis(50)),
        }
    }
}

fn main() {
    let mut found = None;
    for _ in 0..30 {
        if let Some(dev) = find_lid_device() {
            found = Some(dev);
            break;
        }
        thread::sleep(Duration::from_millis(500));
    }
    let Some((dev_path, dev_name)) = found else {
        eprintln!("denial-lid-wake: no SW_LID input device found; exiting");
        std::process::exit(0);
    };

    let uinput = match create_uinput_power_key() {
        Ok(u) => u,
        Err(e) => {
            eprintln!("denial-lid-wake: {e}");
            std::process::exit(1);
        }
    };

    let mut file = match File::open(&dev_path) {
        Ok(f) => f,
        Err(e) => {
            eprintln!("denial-lid-wake: open {}: {e}", dev_path.display());
            std::process::exit(1);
        }
    };

    let mut sw_state = [0u8; 8];
    let rc = unsafe { ioctl(file.as_raw_fd(), EVIOCGSW_8, sw_state.as_mut_ptr()) };
    let mut last_lid: i32 = if rc >= 0 { (sw_state[0] & 1) as i32 } else { 0 };
    let mut last_wake: Option<Instant> = None;

    println!(
        "denial-lid-wake: watching {} ({dev_name}, initial SW_LID={last_lid})",
        dev_path.display()
    );

    let mut buf = [0u8; std::mem::size_of::<InputEvent>()];
    loop {
        if let Err(e) = file.read_exact(&mut buf) {
            eprintln!("denial-lid-wake: read error: {e}");
            std::process::exit(1);
        }
        let ev: InputEvent = unsafe { std::ptr::read_unaligned(buf.as_ptr().cast()) };
        if ev.ev_type == EV_SW && ev.code == SW_LID {
            let prev = last_lid;
            last_lid = ev.value;
            if ev.value == 0 && prev != 0 {
                if let Some(prev_wake) = last_wake {
                    if prev_wake.elapsed() < Duration::from_secs(1) {
                        continue;
                    }
                }
                wait_user_slice_thawed(Duration::from_secs(3));
                thread::sleep(Duration::from_millis(250));
                let (all_off, summary) = internal_panels_off();
                if all_off {
                    emit_power_tap(&uinput);
                    last_wake = Some(Instant::now());
                    println!("denial-lid-wake: lid opened while {summary} -> sent KEY_POWER wake");
                } else {
                    println!("denial-lid-wake: lid opened while {summary} -> no-op");
                }
            }
        }
    }
}
