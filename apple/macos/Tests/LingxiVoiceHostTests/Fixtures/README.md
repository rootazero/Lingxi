# Voice transport fixtures

These three fixed, valid RIFF/WAVE files contain **synthetic tones, not speech**.
They test file decoding, audio transport, stereo-to-mono conversion and resampling;
they do **not** test Apple ASR accuracy, word error rate, pronunciation, or language support.
The filenames select the scripted replay locale, not the language of their audio.
No recordings, personal data, credentials, or third-party audio are included.

Each file is 19,244 bytes: a 44-byte WAV header plus 4,800 stereo frames,
48,000 Hz, signed little-endian PCM16, 0.100 seconds. Left/right amplitudes are
4,000/2,000; frequencies are 440 Hz (`zh-CN`), 550 Hz (`en-US`), and 660 Hz (`fr-FR`).
Samples are `int(amplitude * sin(2*pi*frequency*frame/48000))`, starting at frame zero.
They were generated locally with Python's standard `wave`, `math`, and `struct` modules.

Default tests replace only hardware/Apple recognition and the output destination.
Real AVAudioFile, AudioCapture, AudioFormatConverter, AppleSpeechProvider transcript
assembly, VoiceHost, overlay state and RustVoiceBridgeFFI remain in the replay.
Scripted Chinese, English and French preview/stable/final strings are specified in
`VoiceReplayTests.swift`. These are pipeline expectations, not recognized tone transcripts.

`VoiceLiveTests` use the actual Apple backend only when `LINGXI_VOICE_LIVE_TEST=1`.
They skip explicitly if existing permissions or an installed locale model are missing;
they never prompt or download. They test transport/finalization, allowing an empty
transcript. Human speech, microphone quality, first permission prompts, model downloads,
and visible insertion in actual applications still require manual validation.
