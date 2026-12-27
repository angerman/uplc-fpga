//! One deadline per exchange, including all STREAM acknowledgements during EXEC.
use crate::{proto, Result};
use std::{
    fs::{self, File, OpenOptions},
    io::{self, Read, Write},
    os::unix::{fs::OpenOptionsExt, io::AsRawFd},
    path::PathBuf,
    process::{Child, Command, Stdio},
    time::{Duration, Instant},
};

#[cfg(target_os = "macos")]
mod platform {
    pub type Flag = u64;
    pub type Nfds = u32;
    pub const PREFIX: &str = "cu.usbmodem";
    pub const OPEN_FLAGS: i32 = 0x20000 | 4; // O_NOCTTY | O_NONBLOCK
    pub const RAW_8N1: Flag = 0x300 | 0x800 | 0x8000; // CS8 | CREAD | CLOCAL
    pub const BAUD: Flag = 115200;
}
#[cfg(target_os = "linux")]
mod platform {
    pub type Flag = u32;
    pub type Nfds = usize;
    pub const PREFIX: &str = "ttyACM";
    pub const OPEN_FLAGS: i32 = 0x100 | 0x800;
    pub const RAW_8N1: Flag = 0x30 | 0x80 | 0x800;
    pub const BAUD: Flag = 0x1002; // B115200
}
use platform::*;

// libc ABI (not the Linux kernel's shorter TCGETS structure).
#[derive(Clone, Copy, Default)]
#[repr(C)]
struct Termios {
    input: Flag,
    output: Flag,
    control: Flag,
    local: Flag,
    #[cfg(target_os = "linux")]
    line: u8,
    #[cfg(target_os = "linux")]
    cc: [u8; 32],
    #[cfg(target_os = "macos")]
    cc: [u8; 20],
    ispeed: Flag,
    ospeed: Flag,
}

#[repr(C)]
struct PollFd {
    fd: i32,
    events: i16,
    revents: i16,
}

extern "C" {
    fn tcgetattr(fd: i32, t: *mut Termios) -> i32;
    fn tcsetattr(fd: i32, action: i32, t: *const Termios) -> i32;
    fn cfmakeraw(t: *mut Termios);
    fn cfsetspeed(t: *mut Termios, speed: Flag) -> i32;
    fn poll(fds: *mut PollFd, n: Nfds, timeout: i32) -> i32;
}

fn detect() -> Result<PathBuf> {
    let mut ports = fs::read_dir("/dev")?
        .filter_map(|e| e.ok())
        .filter(|e| e.file_name().to_string_lossy().starts_with(PREFIX));
    let first = ports
        .next()
        .ok_or_else(|| format!("no /dev/{PREFIX}* device found, specify --port or --sim"))?;
    if ports.next().is_some() {
        return Err("multiple USB devices found, specify --port".into());
    }
    Ok(first.path())
}

pub struct Transport(Endpoint);

enum Endpoint {
    Serial(File, Termios),
    Simulator(Child),
}

impl Transport {
    pub fn open(port: Option<&str>, sim: Option<&str>) -> Result<Self> {
        if let Some(bin) = sim {
            let child = Command::new(bin)
                .stdin(Stdio::piped())
                .stdout(Stdio::piped())
                .spawn()?;
            return Ok(Self(Endpoint::Simulator(child)));
        }
        let path = match port {
            Some(s) => s.into(),
            None => detect()?,
        };
        let file = OpenOptions::new()
            .read(true)
            .write(true)
            .custom_flags(OPEN_FLAGS)
            .open(path)?;
        let fd = file.as_raw_fd();
        let mut old = Termios::default();
        // SAFETY: fd is held open and all termios pointers reference live objects.
        unsafe {
            if tcgetattr(fd, &mut old) != 0 {
                return Err(io::Error::last_os_error().into());
            }
            let mut raw = old;
            cfmakeraw(&mut raw);
            raw.input = 0;
            raw.control = RAW_8N1;
            if cfsetspeed(&mut raw, BAUD) != 0 || tcsetattr(fd, 0, &raw) != 0 {
                return Err(io::Error::last_os_error().into());
            }
        }
        Ok(Self(Endpoint::Serial(file, old)))
    }

    pub fn request(&mut self, cmd: u8, payload: &[u8]) -> Result<Vec<u8>> {
        let deadline =
            Instant::now() + Duration::from_secs(if cmd == proto::EXEC { 300 } else { 5 });
        self.send(cmd, payload, deadline)?;
        self.receive(cmd, payload, deadline)
    }

    pub fn exec_streamed(&mut self, args: &[u8], bytes: &[u8]) -> Result<Vec<u8>> {
        let chunks = proto::stream_chunks(args, bytes)?;
        let deadline = Instant::now() + Duration::from_secs(300);
        self.send(proto::EXEC, args, deadline)?;
        for payload in chunks {
            self.send(proto::STREAM, &payload, deadline)?;
            self.receive(proto::STREAM, &payload, deadline)?;
        }
        self.receive(proto::EXEC, args, deadline)
    }

    fn send(&mut self, cmd: u8, payload: &[u8], deadline: Instant) -> Result<()> {
        let frame = proto::frame(cmd, payload)?;
        match &mut self.0 {
            Endpoint::Serial(file, _) => {
                let mut remaining = frame.as_slice();
                while !remaining.is_empty() {
                    ready(file, 4, deadline)?; // POLLOUT
                    match file.write(remaining) {
                        Ok(0) => return Err("serial write stalled".into()),
                        Ok(n) => remaining = &remaining[n..],
                        Err(e) if retry(&e) => continue,
                        Err(e) => return Err(e.into()),
                    }
                }
            }
            Endpoint::Simulator(child) => {
                child.stdin.as_mut().unwrap().write_all(&frame)?;
            }
        }
        Ok(())
    }

    fn receive(&mut self, cmd: u8, payload: &[u8], deadline: Instant) -> Result<Vec<u8>> {
        match &mut self.0 {
            Endpoint::Serial(file, _) => {
                proto::response(&mut TimedRead(file, deadline), cmd, payload)
            }
            Endpoint::Simulator(child) => proto::response(
                &mut TimedRead(child.stdout.as_mut().unwrap(), deadline),
                cmd,
                payload,
            ),
        }
    }
}

impl Drop for Transport {
    fn drop(&mut self) {
        match &mut self.0 {
            Endpoint::Serial(file, old) => {
                // SAFETY: restore the settings read from this still-open descriptor.
                unsafe {
                    tcsetattr(file.as_raw_fd(), 0, old);
                }
            }
            Endpoint::Simulator(child) => {
                drop(child.stdin.take());
                // Allow EOF shutdown, but reap an unresponsive simulator too.
                let deadline = Instant::now() + Duration::from_millis(200);
                let _ = ready(child.stdout.as_ref().unwrap(), 1, deadline);
                if !matches!(child.try_wait(), Ok(Some(_))) {
                    let _ = child.kill();
                    let _ = child.wait();
                }
            }
        }
    }
}

fn retry(e: &io::Error) -> bool {
    matches!(
        e.kind(),
        io::ErrorKind::Interrupted | io::ErrorKind::WouldBlock
    )
}

fn ready(file: &impl AsRawFd, events: i16, deadline: Instant) -> io::Result<()> {
    let mut p = PollFd {
        fd: file.as_raw_fd(),
        events,
        revents: 0,
    };
    loop {
        let ms = deadline
            .saturating_duration_since(Instant::now())
            .as_millis() as i32;
        // SAFETY: exactly one valid pollfd, borrowed descriptor remains open.
        let n = unsafe { poll(&mut p, 1, ms) };
        if n == 0 || ms == 0 {
            return Err(io::Error::new(
                io::ErrorKind::TimedOut,
                "BX transport timed out",
            ));
        }
        if n > 0 {
            return Ok(());
        }
        let e = io::Error::last_os_error();
        if !retry(&e) {
            return Err(e);
        }
    }
}

struct TimedRead<'a, T>(&'a mut T, Instant);
impl<T: Read + AsRawFd> Read for TimedRead<'_, T> {
    fn read(&mut self, buf: &mut [u8]) -> io::Result<usize> {
        loop {
            ready(self.0, 1, self.1)?; // POLLIN
            match self.0.read(buf) {
                Err(e) if retry(&e) => continue,
                other => return other,
            }
        }
    }
}

#[test]
fn empty_stream_exchange() {
    let args = proto::args(&["int:224,bs:".into()]).unwrap();
    let exec = proto::frame(proto::EXEC, &args).unwrap();
    let chunk = proto::frame(proto::STREAM, &[0, 0, 3, 224]).unwrap();
    let mut result = [0; 28];
    result[1] = 3;
    for seq in [0, 1] {
        let ack = proto::frame(0x80, &[seq, 0, 0, 0]).unwrap();
        let reply = proto::frame(0x85, &result).unwrap();
        let peer = format!(
            r#"
import sys
for msg in ({exec:?}, {chunk:?}):
    assert sys.stdin.buffer.read(len(msg)) == bytes(msg)
sys.stdout.buffer.write(bytes({ack:?} + {reply:?}))
"#
        );
        let child = Command::new("timeout")
            .args(["5", "python3", "-Bc", &peer])
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .spawn()
            .unwrap();
        let exchange = Transport(Endpoint::Simulator(child)).exec_streamed(&args, &[]);
        if seq == 0 {
            assert_eq!(exchange.unwrap(), result);
        } else {
            assert_eq!(
                exchange.unwrap_err().to_string(),
                "incorrect transfer acknowledgement"
            );
        }
    }
}
