import { live, type State } from "./session";
import { meeting, leavesMeeting } from "./meeting";

const panels = new Map<number, chrome.runtime.Port>();
type Capture = {
  tab: number;
  window: number;
  room: string;
  id: string;
};
let current: Capture | undefined;
let closing = Promise.resolve();
let creating: Promise<void> | undefined;
let pendingDemo: number | undefined;
const pendingState = new Map<number, State>();

function show(window: number, state: State) {
  const panel = panels.get(window);
  if (panel) panel.postMessage({ state });
  else if (!state.card) pendingState.set(window, state);
}
function stop(state: State = { status: "idle" }) {
  const previous = current;
  current = undefined;
  closing = closing
    .then(async () => {
      await creating?.catch(() => {});
      if (await chrome.offscreen.hasDocument())
        await chrome.offscreen.closeDocument();
    })
    .catch(() => {});
  if (previous) show(previous.window, state);
}
let latest: State = { status: "idle" };
chrome.runtime.onConnect.addListener((port) => {
  if (port.name.startsWith("audio:")) {
    const id = port.name.slice(6);
    if (!current || current.id !== id) port.disconnect();
    else {
      port.onDisconnect.addListener(() => {
        if (current?.id === id) stop({ status: "error" });
      });
    }
    return;
  }
  if (port.name !== "panel") return;
  let win: number | undefined;
  port.onMessage.addListener((message) => {
    if (typeof message.window === "number") {
      win = message.window as number;
      panels.set(win, port);
      const pending = pendingState.get(win);
      pendingState.delete(win);
      if (current?.window === win) show(win, latest);
      else if (pending) show(win, pending);
      if (pendingDemo === win) {
        pendingDemo = undefined;
        port.postMessage({ demo: true });
      }
    }
    const job = current;
    if (!job || win !== job.window || panels.get(win) !== port) return;
    if (message.stop) stop();
    else if (
      latest.status === "selecting" &&
      message.start === job.id &&
      (typeof message.projectId === "string" || message.projectId === null)
    ) {
      void start(job, message.projectId);
    }
  });
  port.onDisconnect.addListener(() => {
    if (win !== undefined && panels.get(win) === port) {
      panels.delete(win);
      if (current?.window === win) stop();
    }
  });
});
chrome.runtime.onMessage.addListener((message) => {
  if (!current || message.id !== current.id || !message.state) return;
  latest = message.state;
  if (
    ["error", "idle", "disconnected", "projectUnavailable"].includes(
      latest.status,
    )
  )
    stop(latest);
  else show(current.window, latest);
});

async function start(job: Capture, projectId: string | null) {
  latest = { status: "starting" };
  show(job.window, latest);
  setTimeout(() => {
    if (current === job && latest.status === "starting")
      stop({ status: "error" });
  }, 22000);
  try {
    await closing;
    if (job !== current) return;
    if (await chrome.offscreen.hasDocument())
      await chrome.offscreen.closeDocument();
    if (job !== current) return;

    creating = chrome.offscreen.createDocument({
      url: "offscreen.html",
      reasons: [chrome.offscreen.Reason.USER_MEDIA],
      justification: "開始した会議タブの音声を再生・文字起こしするため",
    });
    await creating;
    if (job !== current) return;
    const streamId = await chrome.tabCapture.getMediaStreamId({
      targetTabId: job.tab,
    });
    const tab = await chrome.tabs.get(job.tab);
    if (current !== job) return;
    if (!tab.active || tab.pendingUrl || meeting(tab.url) !== job.room)
      return stop({ status: "wrongTab" });
    await chrome.runtime.sendMessage({
      target: "capture",
      id: job.id,
      streamId,
      projectId,
    });
  } catch {
    if (job === current) stop({ status: "error" });
  }
}

chrome.action.onClicked.addListener(async (tab) => {
  const win = tab.windowId;
  const opening = chrome.sidePanel.open({ windowId: win });
  if (!live) pendingDemo = win;
  try {
    await opening;
  } catch {
    pendingDemo = undefined;
    return;
  }
  if (!live) {
    if (pendingDemo === win && panels.has(win)) {
      pendingDemo = undefined;
      panels.get(win)?.postMessage({ demo: true });
    }
    return;
  }
  if (current) stop();
  const room = meeting(tab.url);
  if (!room || tab.id === undefined) {
    latest = { status: "wrongTab" };
    show(win, latest);
    return;
  }
  const job = { window: win, tab: tab.id, room, id: crypto.randomUUID() };
  current = job;
  latest = { status: "selecting", meetingId: job.id };
  show(win, latest);
  // Drop the pending meeting if the panel never connects.
  setTimeout(() => {
    if (current === job && !panels.has(win)) stop();
  }, 3000);
});
chrome.tabs.onRemoved.addListener((id) => {
  if (current?.tab === id) stop();
});
chrome.tabs.onReplaced.addListener((_, id) => {
  if (current?.tab === id) stop();
});
chrome.tabs.onUpdated.addListener((id, change) => {
  if (current?.tab === id && leavesMeeting(current.room, change)) stop();
});
