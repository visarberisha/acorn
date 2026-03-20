use base64::Engine;
use serde::Deserialize;

#[derive(Clone, Copy, Debug, Eq, Hash, PartialEq)]
pub enum AudioSource {
    Mic,
    System,
}

impl AudioSource {
    pub fn as_protocol_value(self) -> &'static str {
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

#[derive(Debug, Deserialize)]
pub struct PushFrameCommand {
    pub source: String,
    pub pcm16: String,
    #[serde(rename = "sample_rate")]
    pub sample_rate: u32,
    pub channels: u16,
    #[serde(rename = "frame_count")]
    pub frame_count: usize,
    pub sequence: u64,
    #[serde(rename = "host_time_ns")]
    pub host_time_ns: u64,
}

#[derive(Debug, Clone)]
pub struct AudioFrame {
    pub source: AudioSource,
    pub samples: Vec<i16>,
    pub sample_rate: u32,
    pub channels: u16,
    pub frame_count: usize,
    pub sequence: u64,
    pub host_time_ns: u64,
}

impl AudioFrame {
    pub fn from_command(command: PushFrameCommand) -> Result<Self, String> {
        let source = AudioSource::try_from(command.source.as_str())?;
        let pcm16 = base64::engine::general_purpose::STANDARD
            .decode(command.pcm16)
            .map_err(|err| format!("Failed to decode audio payload: {err}"))?;

        if pcm16.len() % 2 != 0 {
            return Err("PCM16 payload length was not aligned to 16-bit samples.".into());
        }

        let samples: Vec<i16> = pcm16
            .chunks_exact(2)
            .map(|chunk| i16::from_le_bytes([chunk[0], chunk[1]]))
            .collect();

        let expected_samples = command.frame_count * command.channels as usize;
        if samples.len() != expected_samples {
            return Err(format!(
                "Frame sample count mismatch. expected={} actual={}",
                expected_samples,
                samples.len()
            ));
        }

        Ok(Self {
            source,
            samples,
            sample_rate: command.sample_rate,
            channels: command.channels,
            frame_count: command.frame_count,
            sequence: command.sequence,
            host_time_ns: command.host_time_ns,
        })
    }
}
