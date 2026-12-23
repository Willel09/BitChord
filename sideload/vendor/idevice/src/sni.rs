// Jackson Coxson
// https://gist.github.com/doroved/2c92ddd5e33f257f901c763b728d1b61
//
// Why:
// https://github.com/rustls/rustls/issues/578
// We aren't in control of the certs served.
// Assuming that there's no use for unchecked certs is naive.

use rustls::{
    ClientConfig, DigitallySignedStruct,
    client::{
        WebPkiServerVerifier,
        danger::{HandshakeSignatureValid, ServerCertVerified, ServerCertVerifier},
    },
    pki_types::{CertificateDer, PrivateKeyDer, ServerName, UnixTime, pem::PemObject},
};
use std::sync::Arc;

use crate::{IdeviceError, pairing_file::PairingFile};

// BitChord patch (see sideload/vendor/PATCHES.md): upstream accepted any
// server certificate. lockdownd serves the DeviceCertificate the host minted
// at pairing time, so pin to it (same public key) and check the handshake
// signatures with it instead of skipping them.
#[derive(Debug)]
pub struct NoServerNameVerification {
    inner: Arc<WebPkiServerVerifier>,
    device_certificate: CertificateDer<'static>,
}

impl NoServerNameVerification {
    pub fn new(inner: Arc<WebPkiServerVerifier>, device_certificate: CertificateDer<'static>) -> Self {
        Self { inner, device_certificate }
    }
}

/// DER SubjectPublicKeyInfo of a certificate, if it parses.
#[cfg(not(feature = "pair"))]
fn spki(_cert: &[u8]) -> Option<Vec<u8>> {
    None
}

/// DER SubjectPublicKeyInfo of a certificate, if it parses.
#[cfg(feature = "pair")]
fn spki(cert: &[u8]) -> Option<Vec<u8>> {
    use x509_cert::der::{Decode, Encode};
    let c = x509_cert::Certificate::from_der(cert).ok()?;
    c.tbs_certificate.subject_public_key_info.to_der().ok()
}

/// True when `presented` is the pinned device certificate (byte-identical,
/// or the same subject public key).
pub fn matches_pinned(presented: &[u8], pinned: &[u8]) -> bool {
    if presented == pinned {
        return true;
    }
    match (spki(presented), spki(pinned)) {
        (Some(a), Some(b)) => a == b,
        _ => false,
    }
}

impl ServerCertVerifier for NoServerNameVerification {
    fn verify_server_cert(
        &self,
        end_entity: &CertificateDer<'_>,
        _intermediates: &[CertificateDer<'_>],
        _server_name: &ServerName<'_>,
        _ocsp: &[u8],
        _now: UnixTime,
    ) -> Result<ServerCertVerified, rustls::Error> {
        if matches_pinned(end_entity.as_ref(), self.device_certificate.as_ref()) {
            Ok(ServerCertVerified::assertion())
        } else {
            tracing::warn!("device TLS certificate does not match the pairing record");
            Err(rustls::Error::InvalidCertificate(rustls::CertificateError::ApplicationVerificationFailure))
        }
    }

    fn verify_tls12_signature(
        &self,
        message: &[u8],
        cert: &CertificateDer<'_>,
        dss: &DigitallySignedStruct,
    ) -> Result<HandshakeSignatureValid, rustls::Error> {
        rustls::crypto::verify_tls12_signature(
            message,
            cert,
            dss,
            &rustls::crypto::CryptoProvider::get_default()
                .ok_or(rustls::Error::General("no crypto provider".into()))?
                .signature_verification_algorithms,
        )
    }

    fn verify_tls13_signature(
        &self,
        message: &[u8],
        cert: &CertificateDer<'_>,
        dss: &DigitallySignedStruct,
    ) -> Result<HandshakeSignatureValid, rustls::Error> {
        rustls::crypto::verify_tls13_signature(
            message,
            cert,
            dss,
            &rustls::crypto::CryptoProvider::get_default()
                .ok_or(rustls::Error::General("no crypto provider".into()))?
                .signature_verification_algorithms,
        )
    }

    fn supported_verify_schemes(&self) -> Vec<rustls::SignatureScheme> {
        self.inner.supported_verify_schemes()
    }
}

pub fn create_client_config(pairing_file: &PairingFile) -> Result<ClientConfig, IdeviceError> {
    let mut root_store = rustls::RootCertStore::empty();
    root_store.add(pairing_file.root_certificate.clone())?;
    let private_key = PrivateKeyDer::from_pem_slice(&pairing_file.host_private_key)?;

    let mut config = ClientConfig::builder()
        .with_root_certificates(root_store.clone())
        .with_client_auth_cert(vec![pairing_file.host_certificate.clone()], private_key)?;

    let inner = rustls::client::WebPkiServerVerifier::builder(Arc::new(root_store)).build()?;
    let verifier = Arc::new(NoServerNameVerification::new(
        inner,
        pairing_file.device_certificate.clone(),
    ));
    config.dangerous().set_certificate_verifier(verifier);

    Ok(config)
}

#[cfg(test)]
mod pin_tests {
    use super::matches_pinned;

    #[test]
    fn pinning() {
        assert!(matches_pinned(b"same", b"same"));
        assert!(!matches_pinned(b"other", b"same"));
    }
}
