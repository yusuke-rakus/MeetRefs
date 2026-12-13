import { useEffect, useState } from "react";
import { createRoot } from "react-dom/client";
import {
  ArrowUpRight,
  CircleAlert,
  FileText,
  Folder,
  Globe,
  LockKeyhole,
  Search,
  Play,
  Square,
} from "lucide-react";
import {
  active,
  loadProjects,
  type Card,
  type Project,
  type State,
  type Status,
} from "./session";
import "./style.css";

const labels: Record<Status, string> = {
  idle: "待機中",
  selecting: "開始前",
  starting: "接続中",
  running: "会議音声を確認中",
  error: "接続エラー",
  disconnected: "未接続",
  projectUnavailable: "開始できません",
  wrongTab: "Meet を開いてください",
  searchError: "検索失敗・音声取得中",
};
const problems: Partial<Record<Status, string>> = {
  error: "ローカル API への接続を確認してください。",
  disconnected: "文字起こしまたは検索が未接続です。",
  projectUnavailable: "選択したプロジェクトを取得できませんでした。",
};
function AppIcon() {
  return (
    <svg
      className="app-icon"
      width="40"
      height="40"
      viewBox="0 0 64 64"
      aria-hidden="true"
    >
      <defs>
        <linearGradient id="sky" x2="0" y2="1">
          <stop stopColor="var(--color-sky-400)" />
          <stop offset="0.6" stopColor="var(--color-blue-500)" />
          <stop offset="1" stopColor="var(--color-blue-600)" />
        </linearGradient>
      </defs>
      <rect x="1" y="1" width="62" height="62" rx="16" fill="url(#sky)" />
      <rect
        x="2.5"
        y="2.5"
        width="59"
        height="59"
        rx="14.5"
        fill="none"
        stroke="var(--color-white)"
        strokeOpacity=".35"
      />
      <path
        d="M12 29v6M22 22v20M32 14v36M42 19v26M52 28v8"
        stroke="var(--color-white)"
        strokeLinecap="round"
        strokeWidth="5.5"
      />
    </svg>
  );
}

function Evidence({ card }: { card: Card }) {
  return (
    <article className="evidence">
      <h2>
        <Globe size={16} />
        Web検索の回答
      </h2>
      <p>{card.summary}</p>
      <a href={card.url} target="_blank" rel="noreferrer">
        <span className="file-icon">
          <FileText size={20} strokeWidth={1.8} />
        </span>
        <span className="source">
          {card.source}
          <small>{new URL(card.url).hostname}</small>
        </span>
        <ArrowUpRight size={16} aria-label="新しいタブで開く" />
      </a>
    </article>
  );
}

function EmptyState({ running }: { running: boolean }) {
  return (
    <div className="empty">
      <div className="papers" aria-hidden="true">
        <div className="sheet">
          <i />
          <i />
          <i />
          <i />
        </div>
        <span>
          <Search size={30} strokeWidth={2.5} />
        </span>
      </div>
      <h2>{running ? "会話を確認中" : "Web検索"}</h2>
      <p>
        会議で質問が出ると、
        <br />
        回答と出典がここに表示されます。
      </p>
    </div>
  );
}

function ProjectPicker({
  onStart,
}: {
  onStart: (projectId: string | null) => void;
}) {
  const [projects, setProjects] = useState<Project[] | null>();
  const [selectedId, setSelectedId] = useState("");
  const [attempt, setAttempt] = useState(0);
  useEffect(() => loadProjects(setProjects), [attempt]);
  const selected = projects?.find((project) => project.id === selectedId);
  const loading = projects === undefined;

  return (
    <form
      className="project-picker"
      onSubmit={(event) => {
        event.preventDefault();
        if (!loading) onStart(selected?.id ?? null);
      }}
    >
      <label htmlFor="codex-project">Codex プロジェクト</label>
      <select
        id="codex-project"
        value={selected?.id ?? ""}
        onChange={(event) => setSelectedId(event.target.value)}
        disabled={loading}
      >
        <option value="">プロジェクトなし</option>
        {projects?.map((project) => (
          <option key={project.id} value={project.id}>
            {project.name}
          </option>
        ))}
      </select>
      {loading && <p role="status">プロジェクトを読み込み中</p>}
      {projects?.length === 0 && (
        <p>Codex にローカルプロジェクトがありません。</p>
      )}
      {projects === null && (
        <p role="alert">Codex のプロジェクト一覧を取得できませんでした。</p>
      )}
      {selected && (
        <div className="project-roots">
          {selected.roots.map((path, index) => (
            <p key={index}>{path}</p>
          ))}
        </div>
      )}
      <div className="project-actions">
        <button type="submit" disabled={loading}>
          <Play size={14} />
          会議を開始
        </button>
        {projects === null && (
          <button
            className="secondary"
            type="button"
            onClick={() => {
              setProjects(undefined);
              setAttempt(attempt + 1);
            }}
          >
            再読み込み
          </button>
        )}
      </div>
    </form>
  );
}

let port: chrome.runtime.Port | undefined;
function Panel() {
  const [state, set] = useState<State>({
    status: "idle",
  });
  useEffect(() => {
    let playing = false;
    const channel = chrome.runtime.connect({ name: "panel" });
    port = channel;
    void chrome.windows
      .getCurrent()
      .then((win) => channel.postMessage({ window: win.id }));
    channel.onMessage.addListener((message) => {
      if (message.state) {
        playing =
          active(message.state.status) || message.state.status === "selecting";
        set(message.state);
      }
    });
    const timer = setInterval(() => channel.postMessage({ ping: true }), 20000);
    channel.onDisconnect.addListener(() => {
      clearInterval(timer);
      if (playing) set({ status: "error" });
    });
    return () => {
      clearInterval(timer);
      channel.disconnect();
    };
  }, []);
  const { card, meetingId, projectName, status } = state;
  const running = active(status);
  const problem = problems[status];
  return (
    <main className="panel" data-status={status}>
      <header className="toolbar">
        <AppIcon />
        <div className="identity">
          <h1>Meet Docs</h1>
          <div role="status">
            <span className="indicator" />
            {labels[status]}
          </div>
        </div>
        {!running && status !== "selecting" && (
          <span className="hint">拡張アイコンで開始</span>
        )}
        {running && (
          <button
            onClick={() => port?.postMessage({ stop: true })}
            className="stop"
          >
            <Square size={11} fill="currentColor" />
            停止
          </button>
        )}
      </header>
      {problem && (
        <p role="alert">
          <CircleAlert size={16} />
          {problem}
        </p>
      )}
      {running && projectName && (
        <p className="meeting-project">
          <Folder size={15} aria-hidden="true" />
          <span>{projectName}</span>
        </p>
      )}
      <section className="workspace" aria-live="polite">
        {status === "selecting" && meetingId ? (
          <ProjectPicker
            key={meetingId}
            onStart={(projectId) =>
              port?.postMessage({ start: meetingId, projectId })
            }
          />
        ) : card ? (
          <Evidence key={card.url} card={card} />
        ) : (
          !problem && <EmptyState running={running} />
        )}
      </section>
      <footer>
        <LockKeyhole size={12} />
        文字起こしと質問判定はこの Mac で処理し、検索語を Codex に送信します
      </footer>
    </main>
  );
}
createRoot(document.getElementById("root")!).render(<Panel />);
