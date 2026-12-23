//! JSON-lines protocol between `bitchord-setup` and the Mac setup app
//! (CONTRACT.md "Mac CLI protocol"). One JSON object per line each way.

use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Step {
    Device,
    Signin,
    Install,
    Finish,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum StepState {
    Active,
    Done,
    Error,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum TwoFactorMethod {
    Device,
    Sms,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum ErrorCode {
    #[serde(rename = "wrong_password")]
    WrongPassword,
    #[serde(rename = "locked")]
    Locked,
    #[serde(rename = "2fa_wrong")]
    TwoFactorWrong,
    #[serde(rename = "app_limit")]
    AppLimit,
    /// Free Apple IDs may create only 10 App IDs per 7 days (contract addition).
    #[serde(rename = "app_id_limit")]
    AppIdLimit,
    #[serde(rename = "no_device")]
    NoDevice,
    /// Several iPhones and no `--udid` (follows a `choose_device` event).
    #[serde(rename = "choose_device")]
    ChooseDevice,
    /// Empty password but no saved Keychain password for that Apple ID.
    #[serde(rename = "need_credentials")]
    NeedCredentials,
    #[serde(rename = "untrusted")]
    Untrusted,
    #[serde(rename = "developer_mode_off")]
    DeveloperModeOff,
    #[serde(rename = "anisette")]
    Anisette,
    #[serde(rename = "network")]
    Network,
    #[serde(rename = "other")]
    Other,
}

impl ErrorCode {
    pub fn as_str(self) -> &'static str {
        match self {
            ErrorCode::WrongPassword => "wrong_password",
            ErrorCode::Locked => "locked",
            ErrorCode::TwoFactorWrong => "2fa_wrong",
            ErrorCode::AppLimit => "app_limit",
            ErrorCode::AppIdLimit => "app_id_limit",
            ErrorCode::NoDevice => "no_device",
            ErrorCode::ChooseDevice => "choose_device",
            ErrorCode::NeedCredentials => "need_credentials",
            ErrorCode::Untrusted => "untrusted",
            ErrorCode::DeveloperModeOff => "developer_mode_off",
            ErrorCode::Anisette => "anisette",
            ErrorCode::Network => "network",
            ErrorCode::Other => "other",
        }
    }
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct CertificateInfo {
    pub serial: String,
    pub name: String,
    pub created: String,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct DeviceInfo {
    pub udid: String,
    pub name: String,
    pub ios: String,
    pub paired: bool,
    pub developer_mode: bool,
    pub connection: String,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct PhoneNumber {
    pub id: u32,
    pub number: String,
}

/// stdout events.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(tag = "event", rename_all = "snake_case")]
pub enum Event {
    Step {
        step: Step,
        state: StepState,
        message: String,
    },
    Device {
        udid: String,
        name: String,
        ios: String,
        paired: bool,
        developer_mode: bool,
        /// "usb" or "wifi" (addition; the setup app may ignore it).
        connection: String,
    },
    /// Apple ID remembered in the Keychain (empty string = none).
    SavedAccount {
        apple_id: String,
    },
    /// Several iPhones and no `--udid`: re-run with `--udid` (no stdin reply).
    ChooseDevice {
        devices: Vec<DeviceInfo>,
    },
    NeedCredentials,
    NeedTwoFactor {
        method: TwoFactorMethod,
        /// Trusted numbers the user can switch to (addition).
        #[serde(default, skip_serializing_if = "Vec::is_empty")]
        numbers: Vec<PhoneNumber>,
        /// Apple's message about the previous attempt, if any (addition).
        #[serde(default, skip_serializing_if = "Option::is_none")]
        last_error: Option<String>,
    },
    TooManyCertificates {
        certificates: Vec<CertificateInfo>,
    },
    Progress {
        fraction: f64,
        message: String,
    },
    Error {
        code: ErrorCode,
        message: String,
    },
    Done {
        bundle_id: String,
        expires: String,
    },
}

impl Event {
    pub fn to_line(&self) -> String {
        serde_json::to_string(self).expect("event serializes")
    }
}

/// stdin answers. Unknown keys are ignored; the first recognised key wins.
#[derive(Debug, Clone, PartialEq)]
pub enum Input {
    Credentials {
        apple_id: String,
        password: String,
        remember: bool,
    },
    TwoFactor(String),
    /// `{"sms": <number id>}` — have the code texted to that number.
    Sms(u32),
    /// `{"send_to_devices": true}` — have the code pushed to trusted devices.
    SendToDevices,
    /// `{"resend": true}`
    Resend,
    /// `{"revoke": "SERIAL"}` or `{"revoke": ["A","B"]}`; `{"revoke": null}` / `[]` = don't revoke.
    Revoke(Vec<String>),
    /// `{"cancel": true}`
    Cancel,
}

impl Input {
    pub fn parse(line: &str) -> Option<Input> {
        let v: serde_json::Value = serde_json::from_str(line.trim()).ok()?;
        let o = v.as_object()?;
        if let (Some(id), Some(pw)) = (
            o.get("apple_id").and_then(|x| x.as_str()),
            o.get("password").and_then(|x| x.as_str()),
        ) {
            return Some(Input::Credentials {
                apple_id: id.trim().to_string(),
                password: pw.to_string(),
                remember: o.get("remember").and_then(|x| x.as_bool()).unwrap_or(false),
            });
        }
        if let Some(code) = o.get("two_factor") {
            let code = match code {
                serde_json::Value::String(s) => s.trim().to_string(),
                serde_json::Value::Number(n) => format!("{:06}", n.as_u64()?),
                _ => return None,
            };
            return Some(Input::TwoFactor(code));
        }
        if let Some(id) = o.get("sms").and_then(|x| x.as_u64()) {
            return Some(Input::Sms(id as u32));
        }
        if o.get("send_to_devices").and_then(|x| x.as_bool()) == Some(true) {
            return Some(Input::SendToDevices);
        }
        if o.get("resend").and_then(|x| x.as_bool()) == Some(true) {
            return Some(Input::Resend);
        }
        if let Some(r) = o.get("revoke") {
            let serials = match r {
                serde_json::Value::String(s) if !s.trim().is_empty() => vec![s.trim().to_string()],
                serde_json::Value::Array(a) => a
                    .iter()
                    .filter_map(|x| x.as_str())
                    .map(|s| s.trim().to_string())
                    .filter(|s| !s.is_empty())
                    .collect(),
                _ => Vec::new(),
            };
            return Some(Input::Revoke(serials));
        }
        if o.get("cancel").and_then(|x| x.as_bool()) == Some(true) {
            return Some(Input::Cancel);
        }
        None
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::{Value, json};

    fn v(e: &Event) -> Value {
        serde_json::from_str(&e.to_line()).unwrap()
    }

    #[test]
    fn events_encode_per_contract() {
        assert_eq!(
            v(&Event::Step { step: Step::Signin, state: StepState::Active, message: "Signing in".into() }),
            json!({"event":"step","step":"signin","state":"active","message":"Signing in"})
        );
        assert_eq!(v(&Event::NeedCredentials), json!({"event":"need_credentials"}));
        assert_eq!(v(&Event::SavedAccount { apple_id: "a@b.c".into() }), json!({"event":"saved_account","apple_id":"a@b.c"}));
        assert_eq!(
            v(&Event::ChooseDevice { devices: vec![DeviceInfo { udid: "U".into(), name: "N".into(), ios: "18".into(), paired: false, developer_mode: false, connection: "usb".into() }] }),
            json!({"event":"choose_device","devices":[{"udid":"U","name":"N","ios":"18","paired":false,"developer_mode":false,"connection":"usb"}]})
        );
        assert_eq!(
            v(&Event::NeedTwoFactor { method: TwoFactorMethod::Sms, numbers: vec![], last_error: None }),
            json!({"event":"need_two_factor","method":"sms"})
        );
        assert_eq!(
            v(&Event::TooManyCertificates {
                certificates: vec![CertificateInfo { serial: "AB".into(), name: "Mac".into(), created: "2026-01-01T00:00:00Z".into() }]
            }),
            json!({"event":"too_many_certificates","certificates":[{"serial":"AB","name":"Mac","created":"2026-01-01T00:00:00Z"}]})
        );
        assert_eq!(
            v(&Event::Progress { fraction: 0.42, message: "Signing…".into() }),
            json!({"event":"progress","fraction":0.42,"message":"Signing…"})
        );
        assert_eq!(
            v(&Event::Error { code: ErrorCode::TwoFactorWrong, message: "x".into() }),
            json!({"event":"error","code":"2fa_wrong","message":"x"})
        );
        assert_eq!(
            v(&Event::Done { bundle_id: "b".into(), expires: "2026-12-30T00:00:00Z".into() }),
            json!({"event":"done","bundle_id":"b","expires":"2026-12-30T00:00:00Z"})
        );
        assert_eq!(
            v(&Event::Device { udid: "U".into(), name: "N".into(), ios: "18.2".into(), paired: true, developer_mode: false, connection: "usb".into() }),
            json!({"event":"device","udid":"U","name":"N","ios":"18.2","paired":true,"developer_mode":false,"connection":"usb"})
        );
        for code in [ErrorCode::WrongPassword, ErrorCode::Locked, ErrorCode::AppLimit, ErrorCode::NoDevice,
                     ErrorCode::Untrusted, ErrorCode::DeveloperModeOff, ErrorCode::Anisette, ErrorCode::Network,
                     ErrorCode::Other, ErrorCode::AppIdLimit, ErrorCode::TwoFactorWrong, ErrorCode::ChooseDevice, ErrorCode::NeedCredentials] {
            assert_eq!(serde_json::to_value(code).unwrap(), json!(code.as_str()));
        }
    }

    #[test]
    fn inputs_decode() {
        assert_eq!(
            Input::parse(r#"{"apple_id":" a@b.c ","password":"p w","remember":true}"#),
            Some(Input::Credentials { apple_id: "a@b.c".into(), password: "p w".into(), remember: true })
        );
        assert_eq!(Input::parse(r#"{"two_factor":"123456"}"#), Some(Input::TwoFactor("123456".into())));
        assert_eq!(Input::parse(r#"{"two_factor":12345}"#), Some(Input::TwoFactor("012345".into())));
        assert_eq!(Input::parse(r#"{"revoke":"ABC"}"#), Some(Input::Revoke(vec!["ABC".into()])));
        assert_eq!(Input::parse(r#"{"revoke":["A","B"]}"#), Some(Input::Revoke(vec!["A".into(), "B".into()])));
        assert_eq!(Input::parse(r#"{"revoke":null}"#), Some(Input::Revoke(vec![])));
        assert_eq!(Input::parse(r#"{"sms":2}"#), Some(Input::Sms(2)));
        assert_eq!(Input::parse(r#"{"cancel":true}"#), Some(Input::Cancel));
        assert_eq!(Input::parse("garbage"), None);
        assert_eq!(Input::parse(r#"{"other":1}"#), None);
    }
}
