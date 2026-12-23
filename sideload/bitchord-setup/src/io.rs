//! stdout events (JSON lines or human text) and stdin answers.

use std::{
    io::Write,
    sync::{
        Arc,
        atomic::{AtomicBool, Ordering},
    },
};

use bitchord_sideload::protocol::{Event, Input, StepState};
use tokio::sync::{Mutex, mpsc};

static JSON: AtomicBool = AtomicBool::new(true);

pub fn set_json(json: bool) {
    JSON.store(json, Ordering::SeqCst);
}

pub fn json() -> bool {
    JSON.load(Ordering::SeqCst)
}

pub fn emit(e: &Event) {
    let line = if json() { e.to_line() } else { human(e) };
    let mut out = std::io::stdout().lock();
    let _ = writeln!(out, "{line}");
    let _ = out.flush();
}

fn human(e: &Event) -> String {
    match e {
        Event::Step { step, state, message } => {
            let mark = match state {
                StepState::Active => "…",
                StepState::Done => "✓",
                StepState::Error => "✗",
            };
            format!("{mark} [{}] {message}", serde_json::to_value(step).unwrap().as_str().unwrap_or(""))
        }
        Event::Device { udid, name, ios, paired, developer_mode, connection } => format!(
            "{name} (iOS {ios}, {connection}) {udid} paired={paired} developer_mode={developer_mode}"
        ),
        Event::NeedCredentials => "Apple ID (then password on the next line):".into(),
        Event::NeedTwoFactor { method, numbers, last_error } => {
            let mut s = String::new();
            if let Some(err) = last_error {
                s.push_str(&format!("{err}\n"));
            }
            s.push_str(match method {
                bitchord_sideload::protocol::TwoFactorMethod::Device => "Enter the code shown on your other Apple devices:",
                bitchord_sideload::protocol::TwoFactorMethod::Sms => "Enter the code sent by text message:",
            });
            for n in numbers {
                s.push_str(&format!("\n  (type sms:{} to get a text at {})", n.id, n.number));
            }
            s
        }
        Event::TooManyCertificates { certificates } => {
            let mut s = String::from("Too many certificates. Type the serial to revoke (empty = cancel):");
            for c in certificates {
                s.push_str(&format!("\n  {}  {}  {}", c.serial, c.name, c.created));
            }
            s
        }
        Event::Progress { fraction, message } => format!("  {:>3.0}% {message}", fraction * 100.0),
        Event::Error { code, message } => format!("error ({}): {message}", code.as_str()),
        Event::Done { bundle_id, expires } => format!("done: {bundle_id} (expires {expires})"),
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Expect {
    Credentials,
    TwoFactor,
    Revoke,
}

/// Lines from stdin, read on a plain thread so a blocked read never stalls tokio.
#[derive(Clone)]
pub struct Answers {
    rx: Arc<Mutex<mpsc::UnboundedReceiver<String>>>,
}

impl Answers {
    pub fn spawn() -> Self {
        let (tx, rx) = mpsc::unbounded_channel();
        std::thread::spawn(move || {
            let stdin = std::io::stdin();
            let mut line = String::new();
            loop {
                line.clear();
                match stdin.read_line(&mut line) {
                    Ok(0) | Err(_) => break,
                    Ok(_) => {
                        if tx.send(line.trim_end_matches(['\r', '\n']).to_string()).is_err() {
                            break;
                        }
                    }
                }
            }
        });
        Self { rx: Arc::new(Mutex::new(rx)) }
    }

    async fn line(&self) -> Option<String> {
        self.rx.lock().await.recv().await
    }

    /// Next answer of the expected kind; `None` on EOF. Lines that don't
    /// parse as JSON are read as plain text (human mode).
    pub async fn next(&self, expect: Expect) -> Option<Input> {
        loop {
            let line = self.line().await?;
            if line.trim().is_empty() && expect != Expect::Revoke {
                continue;
            }
            if let Some(i) = Input::parse(&line) {
                if matches!(i, Input::Cancel) {
                    return Some(i);
                }
                let fits = match expect {
                    Expect::Credentials => matches!(i, Input::Credentials { .. }),
                    Expect::TwoFactor => matches!(i, Input::TwoFactor(_) | Input::Sms(_) | Input::SendToDevices | Input::Resend),
                    Expect::Revoke => matches!(i, Input::Revoke(_)),
                };
                if fits {
                    return Some(i);
                }
                continue;
            }
            if line.trim_start().starts_with('{') {
                continue;
            }
            // Plain text.
            let t = line.trim().to_string();
            return Some(match expect {
                Expect::Credentials => {
                    let password = self.line().await?;
                    Input::Credentials { apple_id: t, password, remember: false }
                }
                Expect::TwoFactor => match t.strip_prefix("sms:").and_then(|n| n.parse().ok()) {
                    Some(id) => Input::Sms(id),
                    None => Input::TwoFactor(t),
                },
                Expect::Revoke => Input::Revoke(if t.is_empty() { vec![] } else { vec![t] }),
            });
        }
    }
}
