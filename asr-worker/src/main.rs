use base64::Engine;
use parakeet_rs::ParakeetEOU;
use serde::{Deserialize, Serialize};
use std::collections::HashMap;
use std::fs::OpenOptions;
use std::io::{self, BufRead, Write};
use std::path::PathBuf;

const CHUNK_SIZE: usize = 2560;
const SILENCE_THRESHOLD: f32 = 0.003;
const SILENT_CHUNKS_FOR_FINAL: u32 = 10;
const EOU_MARKER: &str = " [EOU]";

#[derive(Clone, Copy, Debug, Eq, Hash, PartialEq)]
enum AudioSource {
    Mic,
    System,
}

impl AudioSource {
    fn as_protocol_value(self) -> &'static str {
        match self {
            Self::Mic => "MIC",
            Self::System => "SYS",
        }
    }
}

impl TryFrom<&str> for AudioSource {
    type Error = String;

    fn try_from(value: &str) -> Result<Self, Self::Error> {
        match value {
            "MIC" => Ok(Self::Mic),
            "SYS" => Ok(Self::System),
            other => Err(format!("Unsupported audio source: {other}")),
        }
    }
}

#[derive(Deserialize)]
#[serde(tag = "type")]
enum Command {
    #[serde(rename = "start_session")]
    StartSession {
        #[serde(rename = "model_path")]
        model_path: String,
    },
    #[serde(rename = "push_audio")]
    PushAudio {
        source: String,
        pcm16: String,
    },
    #[serde(rename = "stop_session")]
    StopSession,
}

#[derive(Serialize)]
struct Event<'a> {
    #[serde(rename = "type")]
    event_type: &'a str,
    #[serde(skip_serializing_if = "Option::is_none")]
    source: Option<&'a str>,
    #[serde(skip_serializing_if = "Option::is_none")]
    text: Option<&'a str>,
    #[serde(skip_serializing_if = "Option::is_none", rename = "isFinal")]
    is_final: Option<bool>,
    #[serde(skip_serializing_if = "Option::is_none")]
    engine: Option<&'a str>,
    #[serde(skip_serializing_if = "Option::is_none")]
    message: Option<&'a str>,
}

struct SourceState {
    engine: ParakeetEOU,
    audio_buffer: Vec<f32>,
    pending_text: String,
    silent_chunks: u32,
}

impl SourceState {
    fn new(model_path: &PathBuf) -> Result<Self, String> {
        let engine = ParakeetEOU::from_pretrained(model_path, None)
            .map_err(|err| format!("Failed to load Parakeet model from {}: {err}", model_path.display()))?;

        Ok(Self {
            engine,
            audio_buffer: Vec::with_capacity(CHUNK_SIZE * 2),
            pending_text: String::new(),
            silent_chunks: 0,
        })
    }
}

fn main() -> Result<(), Box<dyn std::error::Error>> {
    let stdin = io::stdin();
    let mut session: Option<HashMap<AudioSource, SourceState>> = None;

    for line in stdin.lock().lines() {
        let line = line?;
        if line.trim().is_empty() {
            continue;
        }

        let command: Command = match serde_json::from_str(&line) {
            Ok(command) => command,
            Err(err) => {
                emit_error(&format!("Failed to decode command: {err}"))?;
                continue;
            }
        };

        match command {
            Command::StartSession { model_path } => {
                let model_path = PathBuf::from(model_path);
                let mut sources = HashMap::new();

                let mic_state = match SourceState::new(&model_path) {
                    Ok(state) => state,
                    Err(err) => {
                        emit_error(&err)?;
                        continue;
                    }
                };

                let system_state = match SourceState::new(&model_path) {
                    Ok(state) => state,
                    Err(err) => {
                        emit_error(&err)?;
                        continue;
                    }
                };

                sources.insert(AudioSource::Mic, mic_state);
                sources.insert(AudioSource::System, system_state);
                session = Some(sources);
                emit_ready("parakeet-eou-local")?;
            }
            Command::PushAudio { source, pcm16 } => {
                let Some(sources) = session.as_mut() else {
                    emit_error("Received audio before start_session.")?;
                    continue;
                };

                let source = match AudioSource::try_from(source.as_str()) {
                    Ok(source) => source,
                    Err(err) => {
                        emit_error(&err)?;
                        continue;
                    }
                };

                let Some(state) = sources.get_mut(&source) else {
                    emit_error("Audio source state was not initialized.")?;
                    continue;
                };

                if let Err(err) = process_audio_chunk(state, source, &pcm16) {
                    emit_error(&err)?;
                }
            }
            Command::StopSession => {
                if let Some(mut sources) = session.take() {
                    for (source, state) in &mut sources {
                        if let Err(err) = flush_source(state, *source) {
                            emit_error(&err)?;
                        }
                    }
                }
                break;
            }
        }
    }

    Ok(())
}

fn process_audio_chunk(
    state: &mut SourceState,
    source: AudioSource,
    pcm16_base64: &str,
) -> Result<(), String> {
    let pcm16 = base64::engine::general_purpose::STANDARD
        .decode(pcm16_base64)
        .map_err(|err| format!("Failed to decode audio payload: {err}"))?;

    if pcm16.len() % 2 != 0 {
        return Err("PCM16 payload length was not aligned to 16-bit samples.".into());
    }

    let samples = pcm16
        .chunks_exact(2)
        .map(|chunk| i16::from_le_bytes([chunk[0], chunk[1]]) as f32 / 32768.0);
    state.audio_buffer.extend(samples);

    while state.audio_buffer.len() >= CHUNK_SIZE {
        let chunk: Vec<f32> = state.audio_buffer.drain(..CHUNK_SIZE).collect();
        let is_silent = rms(&chunk) < SILENCE_THRESHOLD;
        let text = state
            .engine
            .transcribe(&chunk, true)
            .map_err(|err| format!("Parakeet transcription failed: {err}"))?;
        let (text, saw_eou) = split_eou_marker(&normalize_transcript_text(&text));

        if !text.is_empty() {
            append_transcript_text(&mut state.pending_text, &text);
            emit_transcript(source, &text, false).map_err(|err| err.to_string())?;
        }

        if is_silent {
            state.silent_chunks += 1;
        } else {
            state.silent_chunks = 0;
        }

        if saw_eou && !state.pending_text.trim().is_empty() {
            let final_text = state.pending_text.trim().to_string();
            emit_boundary(source, "model_eou", &final_text).map_err(|err| err.to_string())?;
            emit_transcript(source, &final_text, true).map_err(|err| err.to_string())?;
            state.pending_text.clear();
            state.silent_chunks = 0;
        } else if state.silent_chunks >= SILENT_CHUNKS_FOR_FINAL && !state.pending_text.trim().is_empty() {
            let final_text = state.pending_text.trim().to_string();
            emit_boundary(source, "silence_timeout", &final_text).map_err(|err| err.to_string())?;
            emit_transcript(source, &final_text, true).map_err(|err| err.to_string())?;
            state.pending_text.clear();
            state.silent_chunks = 0;
        }
    }

    Ok(())
}

fn flush_source(state: &mut SourceState, source: AudioSource) -> Result<(), String> {
    if !state.audio_buffer.is_empty() {
        let mut tail = std::mem::take(&mut state.audio_buffer);
        tail.resize(CHUNK_SIZE, 0.0);
        let text = state
            .engine
            .transcribe(&tail, true)
            .map_err(|err| format!("Parakeet flush failed: {err}"))?;
        let (text, _) = split_eou_marker(&normalize_transcript_text(&text));

        if !text.is_empty() {
            append_transcript_text(&mut state.pending_text, &text);
            emit_transcript(source, &text, false).map_err(|err| err.to_string())?;
        }
    }

    for _ in 0..3 {
        let text = state
            .engine
            .transcribe(&vec![0.0; CHUNK_SIZE], true)
            .map_err(|err| format!("Parakeet flush failed: {err}"))?;
        let (text, _) = split_eou_marker(&normalize_transcript_text(&text));

        if !text.is_empty() {
            append_transcript_text(&mut state.pending_text, &text);
            emit_transcript(source, &text, false).map_err(|err| err.to_string())?;
        }
    }

    if !state.pending_text.trim().is_empty() {
        let final_text = state.pending_text.trim().to_string();
        emit_boundary(source, "stop_session", &final_text).map_err(|err| err.to_string())?;
        emit_transcript(source, &final_text, true).map_err(|err| err.to_string())?;
        state.pending_text.clear();
    }

    Ok(())
}

fn rms(chunk: &[f32]) -> f32 {
    if chunk.is_empty() {
        return 0.0;
    }

    let energy = chunk.iter().map(|sample| sample * sample).sum::<f32>();
    (energy / chunk.len() as f32).sqrt()
}

fn normalize_transcript_text(raw: &str) -> String {
    raw.to_string()
}

fn split_eou_marker(raw: &str) -> (String, bool) {
    if let Some(text) = raw.strip_suffix(EOU_MARKER) {
        return (text.to_string(), true);
    }

    (raw.to_string(), false)
}

fn append_transcript_text(buffer: &mut String, text: &str) {
    if text.is_empty() {
        return;
    }

    buffer.push_str(text);
}

fn emit_ready(engine: &str) -> io::Result<()> {
    emit(Event {
        event_type: "ready",
        source: None,
        text: None,
        is_final: None,
        engine: Some(engine),
        message: None,
    })
}

fn emit_boundary(source: AudioSource, reason: &str, text: &str) -> io::Result<()> {
    eprintln!(
        "ASR boundary source={} reason={} pending={:?}",
        source.as_protocol_value(),
        reason,
        text
    );
    if let Ok(mut log_file) = OpenOptions::new()
        .create(true)
        .append(true)
        .open("/tmp/meetingnotes-asr.log")
    {
        let _ = writeln!(
            log_file,
            "ASR boundary source={} reason={} pending={:?}",
            source.as_protocol_value(),
            reason,
            text
        );
    }

    Ok(())
}

fn emit_transcript(source: AudioSource, text: &str, is_final: bool) -> io::Result<()> {
    eprintln!(
        "ASR transcript source={} final={} text={:?}",
        source.as_protocol_value(),
        is_final,
        text
    );
    if let Ok(mut log_file) = OpenOptions::new()
        .create(true)
        .append(true)
        .open("/tmp/meetingnotes-asr.log")
    {
        let _ = writeln!(
            log_file,
            "ASR transcript source={} final={} text={:?}",
            source.as_protocol_value(),
            is_final,
            text
        );
    }
    emit(Event {
        event_type: "transcript",
        source: Some(source.as_protocol_value()),
        text: Some(text),
        is_final: Some(is_final),
        engine: None,
        message: None,
    })
}

fn emit_error(message: &str) -> io::Result<()> {
    emit(Event {
        event_type: "error",
        source: None,
        text: None,
        is_final: None,
        engine: None,
        message: Some(message),
    })
}

fn emit(event: Event<'_>) -> io::Result<()> {
    let mut stdout = io::stdout().lock();
    serde_json::to_writer(&mut stdout, &event)?;
    stdout.write_all(b"\n")?;
    stdout.flush()
}
