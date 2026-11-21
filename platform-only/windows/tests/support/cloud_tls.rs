//! Real WinHTTP certificate rejection against an isolated self-signed OpenSSL fixture.
//! Requires the OpenSSL command available in the Windows development/test environment.
use super::*;
use std::fs;
use std::net::{TcpListener, TcpStream};
use std::path::PathBuf;
use std::process::{Child, Command, Stdio};
use std::time::{Duration, Instant};

struct Fixture {
    dir: PathBuf,
    server: Option<Child>,
}
impl Drop for Fixture {
    fn drop(&mut self) {
        if let Some(server) = &mut self.server {
            let _ = server.kill();
            let _ = server.wait();
        }
        let _ = fs::remove_dir_all(&self.dir);
    }
}
#[test]
fn cloud_https_rejects_self_signed_certificate_with_default_verification() {
    let dir = std::env::temp_dir().join(format!(
        "lingxi-cloud-untrusted-cert-{}",
        std::process::id()
    ));
    fs::create_dir_all(&dir).unwrap();
    let mut fixture = Fixture { dir, server: None };
    let cert = fixture.dir.join("synthetic-cert.pem");
    let key = fixture.dir.join("synthetic-key.pem");
    assert!(Command::new("openssl")
        .args([
            "req",
            "-x509",
            "-newkey",
            "rsa:2048",
            "-nodes",
            "-days",
            "1",
            "-subj",
            "/CN=localhost"
        ])
        .arg("-keyout")
        .arg(&key)
        .arg("-out")
        .arg(&cert)
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .status()
        .expect("OpenSSL TLS test fixture")
        .success());
    // The self-signed certificate is confined to temp files; no trust-store API is used.
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let address = listener.local_addr().unwrap();
    drop(listener);
    fixture.server = Some(
        Command::new("openssl")
            .args([
                "s_server",
                "-quiet",
                "-www",
                "-accept",
                &address.to_string(),
            ])
            .arg("-cert")
            .arg(&cert)
            .arg("-key")
            .arg(&key)
            .stdout(Stdio::null())
            .stderr(Stdio::null())
            .spawn()
            .unwrap(),
    );
    let until = Instant::now() + Duration::from_secs(5);
    loop {
        assert!(
            fixture
                .server
                .as_mut()
                .unwrap()
                .try_wait()
                .unwrap()
                .is_none(),
            "TLS fixture exited before listening"
        );
        if TcpStream::connect(address).is_ok() {
            break;
        }
        assert!(Instant::now() < until, "TLS fixture failed to listen");
        thread::sleep(Duration::from_millis(10));
    }
    let endpoint = format!("https://{address}/v1/chat/completions");
    let result = start_cloud_post(&endpoint, b"{}", "synthetic-cert-canary")
        .unwrap()
        .wait();
    // ERROR_WINHTTP_SECURE_FAILURE: authenticated TLS is refused before HTTP authorization.
    assert!(
        matches!(result, Err(TransportError::WinHttp(_, 12175))),
        "{result:?}"
    );
}
