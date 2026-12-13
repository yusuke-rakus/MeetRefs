import { connect, live, type State } from "./session";
let started = false;
chrome.runtime.onMessage.addListener((message) => {
  if (!live || started || message.target !== "capture") return;
  started = true;
  void capture(message.id, message.streamId, message.projectId);
});
async function capture(id: string, streamId: string, projectId: string | null) {
  let stream: MediaStream | undefined;
  let context: AudioContext | undefined;
  let session: ReturnType<typeof connect> | undefined;
  let closed = false;
  const control = chrome.runtime.connect({ name: "audio:" + id });
  control.onDisconnect.addListener(end);
  function end() {
    if (closed) return;
    closed = true;
    stream?.getTracks().forEach((t) => t.stop());
    void context?.close();
    session?.stop();
  }
  function report(state: State) {
    if (closed) return;
    void chrome.runtime.sendMessage({ id, state }).catch(end);
    if (["error", "disconnected", "projectUnavailable"].includes(state.status))
      end();
  }
  window.addEventListener("pagehide", end);
  try {
    stream = await navigator.mediaDevices.getUserMedia({
      audio: {
        mandatory: { chromeMediaSource: "tab", chromeMediaSourceId: streamId },
      } as MediaTrackConstraints,
      video: false,
    });
    if (closed) {
      stream.getTracks().forEach((t) => t.stop());
      return;
    }
    stream.getAudioTracks()[0].onended = () => report({ status: "error" });
    context = new AudioContext({ sampleRate: 24000 });
    const source = context.createMediaStreamSource(stream);
    source.connect(context.destination);
    await context.resume();
    await context.audioWorklet.addModule("pcm.js");
    if (closed) return;
    const worklet = new AudioWorkletNode(context, "pcm", {
      channelCount: 1,
      channelCountMode: "explicit",
      numberOfOutputs: 0,
    });
    session = connect(report, projectId);
    worklet.port.onmessage = ({ data }) => session?.audio(data);
    worklet.onprocessorerror = () => report({ status: "error" });
    source.connect(worklet);
  } catch {
    report({ status: "error" });
  }
}
