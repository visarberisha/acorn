pub struct Downsampler48kTo16k {
    remainder: Vec<i16>,
}

impl Downsampler48kTo16k {
    pub fn new() -> Self {
        Self {
            remainder: Vec::with_capacity(6),
        }
    }

    pub fn reset(&mut self) {
        self.remainder.clear();
    }

    pub fn push_frame(&mut self, input: &[i16]) -> Vec<f32> {
        if input.is_empty() {
            return Vec::new();
        }

        let mut buffered = Vec::with_capacity(self.remainder.len() + input.len());
        buffered.extend_from_slice(&self.remainder);
        buffered.extend_from_slice(input);

        let chunk_len = buffered.len() / 3 * 3;
        let mut output = Vec::with_capacity(chunk_len / 3);

        for triplet in buffered[..chunk_len].chunks_exact(3) {
            let filtered =
                (triplet[0] as f32 * 0.2) + (triplet[1] as f32 * 0.6) + (triplet[2] as f32 * 0.2);
            output.push(filtered / 32768.0);
        }

        self.remainder.clear();
        self.remainder.extend_from_slice(&buffered[chunk_len..]);
        output
    }
}
