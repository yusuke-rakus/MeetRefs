declare const __PAIR__: string;
export const live = import.meta.env.MODE === "live";
export type Card = { summary: string; source: string; url: string; web?: true };
export type Project = { id: string; name: string; roots: string[] };
export type Status =
  | "idle"
  | "selecting"
  | "starting"
  | "running"
  | "done"
  | "error"
  | "disconnected"
  | "projectUnavailable"
  | "wrongTab"
  | "searchError";
export type State = {
  status: Status;
  card?: Card;
  meetingId?: string;
  projectName?: string;
};
export const active = (s: Status) =>
  s === "starting" || s === "running" || s === "searchError";
function publicLink(url: string) {
  if (url.length > 2048 || /[\s\\\p{Cc}\p{Cf}]/u.test(url)) return false;
  const host = url.match(/^https:\/\/([^/?#]+)(?:[/?#]|$)/)?.[1]?.toLowerCase();
  if (
    !host ||
    host.length > 253 ||
    !/^(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}$/.test(host)
  )
    return false;
  try {
    if (new URL(url).hostname !== host) return false;
  } catch {
    return false;
  }
  return !/(^|\.)(localhost|local|internal|lan|home|arpa|invalid|test|onion|slack\.com|docs\.google\.com|drive\.google\.com)$/.test(
    host,
  );
}

export function validCard(c: Card, real: boolean) {
  if (
    typeof c?.summary !== "string" ||
    !c.summary.trim() ||
    [...c.summary].length > 100 ||
    typeof c.source !== "string" ||
    !c.source.trim() ||
    [...c.source].length > 80 ||
    typeof c.url !== "string" ||
    c.url.length > 2048
  )
    return false;
  if (c.web === true)
    return real ? publicLink(c.url) : c.url === "web-demo.html";
  return (
    c.web === undefined &&
    (real
      ? /^https:\/\/(?:docs\.google\.com\/document\/d\/[\w-]{10,}\/edit|drive\.google\.com\/file\/d\/[\w-]{10,}\/view|[a-z0-9][a-z0-9-]{0,62}\.slack\.com\/archives\/[CGD][A-Z0-9]{6,}\/p[0-9]{16})$/.test(
          c.url,
        )
      : c.url === "memo.html")
  );
}

function pairedSocket(route: string, hello = __PAIR__) {
  const socket = new WebSocket("ws://127.0.0.1:8765/" + route);
  socket.onopen = () => socket.send(hello);
  return socket;
}

function validProject(value: unknown): value is Project {
  if (!value || typeof value !== "object") return false;
  const { id, name, roots } = value as Partial<Project>;
  return (
    typeof id === "string" &&
    id.length > 0 &&
    typeof name === "string" &&
    name.trim().length > 0 &&
    Array.isArray(roots) &&
    roots.length > 0 &&
    roots.every((path) => typeof path === "string")
  );
}

export function loadProjects(onResult: (projects: Project[] | null) => void) {
  const socket = pairedSocket("projects");
  let pending = true;
  const timer = setTimeout(() => finish(null), 8000);
  function close() {
    pending = false;
    clearTimeout(timer);
    socket.close();
  }
  function finish(projects: Project[] | null) {
    if (!pending) return;
    close();
    onResult(projects);
  }
  socket.onclose = () => finish(null);
  socket.onmessage = ({ data }) => {
    if (!pending) return;
    try {
      const { projects } = JSON.parse(data);
      finish(
        Array.isArray(projects) && projects.every(validProject)
          ? projects
          : null,
      );
    } catch {
      finish(null);
    }
  };
  return close;
}

export function connect(
  onChange: (state: State) => void,
  projectId?: string | null,
) {
  const socket = pairedSocket(
    live ? "live" : "demo",
    live && projectId
      ? JSON.stringify({ pair: __PAIR__, projectId })
      : __PAIR__,
  );
  let state: State = { status: "starting" };
  let ended = false;
  const timer = setTimeout(() => finish("error"), projectId ? 18000 : 12000);
  function finish(status: Status) {
    if (ended) return;
    ended = true;
    clearTimeout(timer);
    socket.close();
    onChange({ ...state, status });
  }
  socket.onclose = () => finish("error");
  socket.onmessage = ({ data }) => {
    if (ended) return;
    try {
      const { status, card, projectName } = JSON.parse(data);
      if (card) {
        if (!validCard(card, live)) return;
        state = { ...state, card };
      } else if (status === "running" || status === "searchError") {
        clearTimeout(timer);
        state = { ...state, status };
        if (live && typeof projectName === "string")
          state.projectName = projectName;
      } else if (
        status === "done" ||
        status === "disconnected" ||
        status === "projectUnavailable"
      )
        return finish(status);
      else return finish("error");
      onChange(state);
    } catch {
      finish("error");
    }
  };
  onChange(state);
  return {
    stop: () => finish("idle"),
    audio(buffer: ArrayBuffer) {
      if (ended || state.status === "starting") return;
      if (socket.readyState !== WebSocket.OPEN || socket.bufferedAmount > 96000)
        return finish("error");
      socket.send(buffer);
    },
  };
}
