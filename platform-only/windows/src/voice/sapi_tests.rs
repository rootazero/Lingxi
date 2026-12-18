//! Opt-in native acceptance: explicit synthetic input, never a microphone/default input.
use super::*;
use std::process::Command;
use std::time::Duration;

const EXPECTED: &str = "\u{4eca}\u{5929}\u{5929}\u{6c14}\u{5f88}\u{597d}";

fn synthetic_pcm() -> Vec<u8> {
    // System.Speech is synthesis-only. WAV bytes cross an anonymous pipe, never a file.
    let script = r#"
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Speech
$wav = [IO.MemoryStream]::new()
$synth = [System.Speech.Synthesis.SpeechSynthesizer]::new()
try {
    $voiceId = 'TTS_MS_ZH-CN_HUIHUI_11.0'
    $voices = @($synth.GetInstalledVoices() | Where-Object {
        $_.Enabled -and $_.VoiceInfo.Id -ceq $voiceId -and $_.VoiceInfo.Culture.Name -ceq 'zh-CN'
    })
    if ($voices.Count -ne 1) { throw 'Expected exact installed synthesis voice' }
    $synth.SelectVoice($voices[0].VoiceInfo.Name)
    if ($synth.Voice.Id -cne $voiceId) { throw 'Unexpected selected synthesis voice' }
    [Console]::Error.WriteLine("SynthesisVoice=$($synth.Voice.Id)")
    $synth.SetOutputToWaveStream($wav)
    $synth.Speak((-join ([char[]](0x4eca, 0x5929, 0x5929, 0x6c14, 0x5f88, 0x597d))))
    $synth.SetOutputToNull()
    $wav.Position = 0
    $stdout = [Console]::OpenStandardOutput()
    $wav.CopyTo($stdout)
    $stdout.Flush()
} finally { $synth.Dispose(); $wav.Dispose() }
"#;
    let output = Command::new("powershell.exe")
        .args(["-NoProfile", "-NonInteractive", "-STA", "-Command", script])
        .output()
        .expect("synthesis process");
    eprint!("{}", String::from_utf8_lossy(&output.stderr));
    assert!(output.status.success(), "synthesis exit: {}", output.status);
    let wav = output.stdout;
    assert_eq!(&wav[..4], b"RIFF");
    assert_eq!(&wav[8..12], b"WAVE");
    let mut rest = &wav[12..];
    let mut pcm = None;
    let mut saw_format = false;
    while rest.len() >= 8 {
        let size = u32::from_le_bytes(rest[4..8].try_into().unwrap()) as usize;
        let chunk = &rest[8..8 + size];
        match &rest[..4] {
            b"fmt " => {
                // Exact mono signed PCM16 / 22050 Hz from the separately proved synthesizer.
                assert_eq!(
                    &chunk[..16],
                    &[1, 0, 1, 0, 34, 86, 0, 0, 68, 172, 0, 0, 2, 0, 16, 0]
                );
                saw_format = true;
            }
            b"data" => pcm = Some(chunk.to_vec()),
            _ => {}
        }
        rest = &rest[8 + size + size % 2..];
    }
    assert!(saw_format);
    let pcm = pcm.expect("PCM chunk");
    println!(
        "Synthetic PCM bytes={} format=mono/22050/PCM16; no disk audio",
        pcm.len()
    );
    pcm
}

fn next(owner: &mut VoiceOwner) -> WorkerMessage {
    owner
        .worker
        .as_ref()
        .unwrap()
        .messages
        .as_ref()
        .unwrap()
        .recv_timeout(Duration::from_secs(20))
        .expect("native event deadline")
}

// Joining is only a test assertion after the event boundary, never a production owner operation.
fn join_in_test(owner: &mut VoiceOwner) {
    owner
        .worker
        .take()
        .unwrap()
        .thread
        .join()
        .expect("normal COM owner termination");
}

#[test]
#[ignore = "Requires an installed zh-CN desktop SAPI recognizer and the exact Chinese synthesis voice; explicit synthetic PCM only"]
fn native_sapi_synthetic_final_and_started_cancellation() {
    let pcm = synthetic_pcm();
    let mut owner = VoiceOwner::default();
    let session = owner
        .start_synthetic(
            1,
            PrivacyFact::KnownNonSensitive,
            SyntheticPcm::mono_22050_pcm16(pcm.clone()).unwrap(),
            Instant::now() + Duration::from_secs(15),
            0,
        )
        .unwrap();
    let started = next(&mut owner);
    assert!(matches!(started.event, WorkerEvent::Started));
    owner.deliver(started, 1);
    assert_eq!(owner.state, VoiceState::Capturing);
    owner.finish(session, 2);
    let stopped = next(&mut owner);
    assert!(
        matches!(&stopped.event, WorkerEvent::Stopped(Ok(_))),
        "native recognition failed"
    );
    owner.deliver(stopped, 3);
    join_in_test(&mut owner);
    assert_eq!(owner.state, VoiceState::Completed);
    let final_text = owner.take_final(session).unwrap();
    assert_eq!(final_text.text, EXPECTED);
    println!(
        "Native transcript equality=EXACT expected={EXPECTED} actual={}",
        final_text.text
    );
    assert!(owner.take_final(session).is_none());

    let mut padded = pcm;
    padded.resize(padded.len() + 22050 * 2 * 120, 0);
    let cancelling = owner
        .start_synthetic(
            2,
            PrivacyFact::KnownNonSensitive,
            SyntheticPcm::mono_22050_pcm16(padded).unwrap(),
            Instant::now() + Duration::from_secs(15),
            4,
        )
        .unwrap();
    let started = next(&mut owner);
    assert!(matches!(started.event, WorkerEvent::Started));
    owner.deliver(started, 5);
    assert_eq!(owner.state, VoiceState::Capturing);
    assert_eq!(
        owner.start_synthetic(
            3,
            PrivacyFact::KnownNonSensitive,
            SyntheticPcm::mono_22050_pcm16(vec![0, 0]).unwrap(),
            Instant::now() + Duration::from_secs(15),
            5
        ),
        Err(VoiceError::Busy)
    );
    owner.cancel(cancelling, 6);
    assert!(owner.take_final(cancelling).is_none());
    assert!(
        owner.worker.as_ref().unwrap().messages.is_none(),
        "cancel must close queued delivery"
    );
    join_in_test(&mut owner);
    owner.poll(7);
    assert!(owner.take_final(cancelling).is_none());
    assert!(owner.take_final(session).is_none());
    owner.dispose(8);
    println!("Native started-stream cancellation=no consumer final; COM worker joined normally in test only");
    println!("Offline/disconnected=NOT VERIFIED; microphone=NOT ACCESSED; host/UI=NOT WIRED");
}
