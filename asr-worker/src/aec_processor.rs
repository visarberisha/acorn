use std::collections::VecDeque;

use sonora::config::{
    EchoCanceller, HighPassFilter, MaxProcessingRate, NoiseSuppression, NoiseSuppressionLevel,
};
use sonora::{AudioProcessing, Config, StreamConfig};

#[derive(Clone, Copy)]
struct RenderFrameTiming {
    sequence: u64,
    host_time_ns: u64,
}

pub struct AecProcessor {
    sample_rate: u32,
    channels: u16,
    render_timing: VecDeque<RenderFrameTiming>,
    smoothed_delay_ms: Option<f64>,
    apm: AudioProcessing,
    stream_config: StreamConfig,
}

impl AecProcessor {
    pub fn new(sample_rate: u32, channels: u16) -> Result<Self, String> {
        let stream_config = StreamConfig::new(sample_rate, channels);
        let config = Config {
            pipeline: sonora::config::Pipeline {
                maximum_internal_processing_rate: MaxProcessingRate::Rate48kHz,
                ..Default::default()
            },
            high_pass_filter: Some(HighPassFilter::default()),
            echo_canceller: Some(EchoCanceller::default()),
            noise_suppression: Some(NoiseSuppression {
                level: NoiseSuppressionLevel::High,
                analyze_linear_aec_output_when_available: true,
            }),
            ..Default::default()
        };

        let mut apm = AudioProcessing::builder()
            .config(config)
            .render_config(stream_config)
            .capture_config(stream_config)
            .echo_detector(true)
            .build();
        apm.set_capture_output_used(true);

        Ok(Self {
            sample_rate,
            channels,
            render_timing: VecDeque::with_capacity(64),
            smoothed_delay_ms: None,
            apm,
            stream_config,
        })
    }

    pub fn reset(&mut self) -> Result<(), String> {
        *self = Self::new(self.sample_rate, self.channels)?;
        Ok(())
    }

    pub fn process_render_frame(
        &mut self,
        frame: &[i16],
        sequence: u64,
        host_time_ns: u64,
    ) -> Result<(), String> {
        self.render_timing.push_back(RenderFrameTiming {
            sequence,
            host_time_ns,
        });
        while self.render_timing.len() > 64 {
            self.render_timing.pop_front();
        }

        let mut output = vec![0i16; frame.len()];
        self.apm
            .process_render_i16_with_config(frame, &self.stream_config, &self.stream_config, &mut output)
            .map_err(|err| format!("AEC render processing failed: {err}"))?;
        Ok(())
    }

    pub fn process_capture_frame(
        &mut self,
        frame: &[i16],
        host_time_ns: u64,
    ) -> Result<Vec<i16>, String> {
        if let Some(delay_ms) = self.estimate_delay_ms(host_time_ns) {
            let _ = self.apm.set_stream_delay_ms(delay_ms);
        }

        let mut output = vec![0i16; frame.len()];
        self.apm
            .process_capture_i16_with_config(frame, &self.stream_config, &self.stream_config, &mut output)
            .map_err(|err| format!("AEC capture processing failed: {err}"))?;
        Ok(output)
    }

    pub fn stats_summary(&self) -> String {
        let stats = self.apm.statistics();
        format!(
            "erl={:?} erle={:?} delay_ms={:?} residual_echo={:?} divergent_filter_fraction={:?} render_seq={:?}",
            stats.echo_return_loss,
            stats.echo_return_loss_enhancement,
            stats.delay_ms.or(Some(self.apm.stream_delay_ms())),
            stats.residual_echo_likelihood,
            stats.divergent_filter_fraction,
            self.render_timing.back().map(|timing| timing.sequence),
        )
    }

    fn estimate_delay_ms(&mut self, capture_host_time_ns: u64) -> Option<i32> {
        while self.render_timing.len() > 1
            && self.render_timing[1].host_time_ns <= capture_host_time_ns
        {
            self.render_timing.pop_front();
        }

        let latest_render = self
            .render_timing
            .iter()
            .rev()
            .find(|timing| timing.host_time_ns <= capture_host_time_ns)
            .copied()
            .or_else(|| self.render_timing.back().copied())?;

        let raw_delay_ms =
            (capture_host_time_ns.saturating_sub(latest_render.host_time_ns) as f64 / 1_000_000.0)
                .clamp(0.0, 500.0);
        let smoothed = match self.smoothed_delay_ms {
            Some(existing) => (existing * 0.8) + (raw_delay_ms * 0.2),
            None => raw_delay_ms,
        };
        self.smoothed_delay_ms = Some(smoothed);
        Some(smoothed.round() as i32)
    }
}
