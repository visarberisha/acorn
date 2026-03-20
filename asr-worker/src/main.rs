mod aec_processor;
mod audio_frame;
mod resampler;

use aec_processor::AecProcessor;
use audio_frame::{AudioFrame, AudioSource, PushFrameCommand};
use parakeet_rs::ParakeetEOU;
use resampler::Downsampler48kTo16k;
use serde::{Deserialize, Serialize};
use std::fs::OpenOptions;
use std::io::{self, BufRead, Write};
use std::path::PathBuf;
use std::time::Duration;

const CHUNK_SIZE: usize = 2560;
const AEC_FRAME_SAMPLE_RATE: u32 = 48_000;
const AEC_FRAME_CHANNELS: u16 = 1;
const AEC_FRAME_COUNT: usize = 480;
const SILENCE_THRESHOLD: f32 = 0.003;
const SILENT_CHUNKS_FOR_FINAL: u32 = 10;
const EOU_MARKER: &str = " [EOU]";

#[derive(Deserialize)]
#[serde(tag = "type")]
enum Command {
    #[serde(rename = "start_session")]
    StartSession {
        #[serde(rename = "model_path")]
        model_path: String,
    },
    #[serde(rename = "push_frame")]
    PushFrame {
        #[serde(flatten)]
        frame: PushFrameCommand,
    },
    #[serde(rename = "reset_processing")]
    ResetProcessing { reason: String },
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

struct Session {
    aec: AecProcessor,
    mic_state: SourceState,
    system_state: SourceState,
    mic_downsampler: Downsampler48kTo16k,
    system_downsampler: Downsampler48kTo16k,
    last_stats_log_at_ns: Option<u64>,
}

impl Session {
    fn new(model_path: PathBuf) -> Result<Self, String> {
        Ok(Self {
            aec: AecProcessor::new(AEC_FRAME_SAMPLE_RATE, AEC_FRAME_CHANNELS)?,
            mic_state: SourceState::new(&model_path)?,
            system_state: SourceState::new(&model_path)?,
            mic_downsampler: Downsampler48kTo16k::new(),
            system_downsampler: Downsampler48kTo16k::new(),
            last_stats_log_at_ns: None,
        })
    }

    fn reset_processing(&mut self, reason: &str) -> Result<(), String> {
        eprintln!("AEC reset reason={reason}");
        self.aec.reset()?;
        self.mic_downsampler.reset();
        self.system_downsampler.reset();
        self.last_stats_log_at_ns = None;
        Ok(())
    }

    fn handle_frame(&mut self, frame: AudioFrame) -> Result<(), String> {
        validate_frame_shape(&frame)?;

        match frame.source {
            AudioSource::System => {
                self.aec
                    .process_render_frame(&frame.samples, frame.sequence, frame.host_time_ns)?;
                let downsampled = self.system_downsampler.push_frame(&frame.samples);
                append_asr_samples(&mut self.system_state, AudioSource::System, &downsampled)
            }
            AudioSource::Mic => {
                let processed = self
                    .aec
                    .process_capture_frame(&frame.samples, frame.host_time_ns)?;
                let downsampled = self.mic_downsampler.push_frame(&processed);
                append_asr_samples(&mut self.mic_state, AudioSource::Mic, &downsampled)?;
                self.maybe_log_aec_stats(frame.host_time_ns);
                Ok(())
            }
        }
    }

    fn flush(mut self) -> Result<(), String> {
        flush_source(&mut self.mic_state, AudioSource::Mic)?;
        flush_source(&mut self.system_state, AudioSource::System)?;
        Ok(())
    }

    fn maybe_log_aec_stats(&mut self, host_time_ns: u64) {
        let log_interval_ns = Duration::from_secs(1).as_nanos() as u64;
        let should_log = self
            .last_stats_log_at_ns
            .map(|last| host_time_ns.saturating_sub(last) >= log_interval_ns)
            .unwrap_or(true);

        guard_should_log(should_log, || {
            self.last_stats_log_at_ns = Some(host_time_ns);
            eprintln!("AEC stats {}", self.aec.stats_summary());
        });
    }
}

fn guard_should_log<F: FnOnce()>(should_log: bool, action: F) {
    if should_log {
        action();
    }
}

fn main() -> Result<(), Box<dyn std::error::Error>> {
    let stdin = io::stdin();
    let mut session: Option<Session> = None;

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
            Command::StartSession { model_path } => match Session::new(PathBuf::from(model_path)) {
                Ok(new_session) => {
                    session = Some(new_session);
                    emit_ready("parakeet-eou-local+sonora-aec3")?;
                }
                Err(err) => emit_error(&err)?,
            },
            Command::PushFrame { frame } => {
                let Some(session) = session.as_mut() else {
                    emit_error("Received audio before start_session.")?;
                    continue;
                };

                match AudioFrame::from_command(frame).and_then(|frame| session.handle_frame(frame)) {
                    Ok(()) => {}
                    Err(err) => emit_error(&err)?,
                }
            }
            Command::ResetProcessing { reason } => {
                if let Some(session) = session.as_mut() {
                    if let Err(err) = session.reset_processing(&reason) {
                        emit_error(&err)?;
                    }
                }
            }
            Command::StopSession => {
                if let Some(session) = session.take() {
                    if let Err(err) = session.flush() {
                        emit_error(&err)?;
                    }
                }
                break;
            }
        }
    }

    Ok(())
}

fn validate_frame_shape(frame: &AudioFrame) -> Result<(), String> {
    if frame.sample_rate != AEC_FRAME_SAMPLE_RATE {
        return Err(format!(
            "Unsupported frame sample rate {}. Expected {}.",
            frame.sample_rate, AEC_FRAME_SAMPLE_RATE
        ));
    }

    if frame.channels != AEC_FRAME_CHANNELS {
        return Err(format!(
            "Unsupported frame channel count {}. Expected {}.",
            frame.channels, AEC_FRAME_CHANNELS
        ));
    }

    if frame.frame_count != AEC_FRAME_COUNT {
        return Err(format!(
            "Unsupported frame size {}. Expected {}.",
            frame.frame_count, AEC_FRAME_COUNT
        ));
    }

    Ok(())
}

fn append_asr_samples(
    state: &mut SourceState,
    source: AudioSource,
    samples: &[f32],
) -> Result<(), String> {
    state.audio_buffer.extend_from_slice(samples);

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
        .open("/tmp/acorn-asr.log")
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
        .open("/tmp/acorn-asr.log")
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
