// AudioWorklet runs at the context's 24 kHz. Transfer 100 ms of mono PCM16.
class PCM extends AudioWorkletProcessor {
  block = new Int16Array(2400);
  index = 0;
  process(inputs) {
    const samples = inputs[0][0];
    if (samples)
      for (const value of samples) {
        this.block[this.index++] = Math.max(
          -32768,
          Math.min(32767, value * 32768),
        );
        if (this.index === this.block.length) {
          this.port.postMessage(this.block.buffer, [this.block.buffer]);
          this.block = new Int16Array(2400);
          this.index = 0;
        }
      }
    return true;
  }
}
registerProcessor("pcm", PCM);
