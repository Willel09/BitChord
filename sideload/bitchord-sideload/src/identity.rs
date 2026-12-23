//! Signing identity handed from the Mac to the phone:
//! `SelfSign/identity.p12` + `SelfSign/identity.json`.

use isideload::sideload::cert_identity::CertificateIdentity;
use rootcause::prelude::*;
use rsa::{RsaPrivateKey, pkcs8::DecodePrivateKey};
use serde::{Deserialize, Serialize};
use std::time::{SystemTime, UNIX_EPOCH};
use x509_cert::Certificate;

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct IdentityJson {
    pub team_id: String,
    pub cert_serial: String,
    pub p12_password: String,
    /// Development certificate machine name (always `BitChord`).
    #[serde(default)]
    pub machine_name: String,
    /// Unix seconds the certificate stops being valid.
    #[serde(default)]
    pub cert_expires_unix: i64,
}

pub fn random_password() -> String {
    use rand::RngCore;
    let mut b = [0u8; 16];
    rand::thread_rng().fill_bytes(&mut b);
    hex::encode(b)
}

pub fn cert_not_after_unix(cert: &Certificate) -> i64 {
    let t: SystemTime = cert.tbs_certificate.validity.not_after.to_system_time();
    t.duration_since(UNIX_EPOCH).map(|d| d.as_secs() as i64).unwrap_or(0)
}

/// Exports the identity as a password-protected PKCS#12 plus its metadata.
pub async fn export(cert: &CertificateIdentity, team_id: &str) -> Result<(Vec<u8>, IdentityJson), Report> {
    let password = random_password();
    let p12 = cert.as_p12(&password).await.context("Failed to export the signing identity")?;
    Ok((
        p12,
        IdentityJson {
            team_id: team_id.to_string(),
            cert_serial: cert.get_serial_number(),
            p12_password: password,
            machine_name: cert.machine_name.clone(),
            cert_expires_unix: cert_not_after_unix(&cert.certificate),
        },
    ))
}

/// PKCS#8 DER of the private key inside `identity.p12`.
pub fn private_key_der_from_p12(p12: &[u8], password: &str) -> Result<Vec<u8>, Report> {
    let ks = p12_keystore::KeyStore::from_pkcs12(p12, password, p12_keystore::Pkcs12ImportPolicy::Relaxed)
        .map_err(|e| report!("Could not read the signing identity: {e:?}"))?;
    let (_, chain) = ks
        .private_key_chain()
        .ok_or_else(|| report!("The signing identity has no private key"))?;
    let der = chain.key().as_der().to_vec();
    // Validate it is an RSA key isideload can use.
    RsaPrivateKey::from_pkcs8_der(&der).context("The signing identity's key is not RSA")?;
    Ok(der)
}

#[cfg(test)]
mod tests {
    use super::*;
    use rcgen::{CertificateParams, KeyPair, PKCS_RSA_SHA256};
    use rsa::pkcs8::{EncodePrivateKey, LineEnding};
    use x509_cert::der::Decode;

    #[tokio::test]
    async fn p12_roundtrip() {
        let key = RsaPrivateKey::new(&mut rand::thread_rng(), 2048).unwrap();
        let kp = KeyPair::from_pkcs8_pem_and_sign_algo(&key.to_pkcs8_pem(LineEnding::LF).unwrap(), &PKCS_RSA_SHA256).unwrap();
        let params = CertificateParams::new(vec!["BitChord".into()]).unwrap();
        let der = params.self_signed(&kp).unwrap().der().to_vec();
        let cert = Certificate::from_der(&der).unwrap();
        let ident = CertificateIdentity {
            machine_id: "MID".into(),
            machine_name: "BitChord".into(),
            private_key: key.clone(),
            certificate: cert,
        };
        let (p12, json) = export(&ident, "TEAM123456").await.unwrap();
        assert_eq!(json.team_id, "TEAM123456");
        assert_eq!(json.machine_name, "BitChord");
        assert_eq!(json.p12_password.len(), 32);
        assert!(json.cert_expires_unix > 0);
        let back = private_key_der_from_p12(&p12, &json.p12_password).unwrap();
        assert_eq!(back, key.to_pkcs8_der().unwrap().as_bytes());
        assert!(private_key_der_from_p12(&p12, "wrong").is_err());
        let s: IdentityJson = serde_json::from_str(&serde_json::to_string(&json).unwrap()).unwrap();
        assert_eq!(s, json);
    }
}
