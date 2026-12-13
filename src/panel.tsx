import { useEffect, useState } from "react";
import { createRoot } from "react-dom/client";
import {
  ArrowUpRight,
  Check,
  ChevronsUpDown,
  CircleAlert,
  Copy,
  Folder,
  Globe,
  Info,
  LoaderCircle,
  LockKeyhole,
  Play,
  RefreshCw,
  Search,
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
import { MeetingArt } from "./meeting-art";
import "./style.css";

const labels: Record<Status, string> = {
  idle: "待機中",
  selecting: "開始前",
  starting: "接続中",
  running: "会議音声を確認中",
  error: "接続エラー",
  disconnected: "未接続",
  projectUnavailable: "開始できません",
  wrongTab: "会議未選択",
  searchError: "検索失敗・音声取得中",
};
const problems: Partial<Record<Status, string>> = {
  error:
    "ローカル API と Google Meet の接続を確認して、拡張アイコンをもう一度クリックしてください。",
  disconnected:
    "LM Studio の起動と Codex のログインを確認して、拡張アイコンをもう一度クリックしてください。",
  projectUnavailable:
    "拡張アイコンをクリックして、別のプロジェクトを選ぶか「プロジェクトなし」で開始してください。",
};

function Help() {
  return (
    <>
      <button
        type="button"
        className="tool"
        aria-label="使い方"
        title="使い方"
        popoverTarget="help"
      >
        <Info size={19} />
      </button>
      <aside id="help" popover="auto" aria-label="使い方">
        <h2>Meet Docs の使い方</h2>
        <p>
          参加者の同意を得て、Google Meet
          の会議タブで拡張アイコンをクリックし、「会議を開始」を押します。
        </p>
        <p>
          対象はタブで再生される音声です。自分のマイクの音声は直接取り込みません。
        </p>
        <p>
          文字起こしと質問判定はこの Mac
          で行います。外部に検索語を送信できる会議でのみ使用してください。
        </p>
        <button type="button" popoverTarget="help" popoverTargetAction="hide">
          閉じる
        </button>
      </aside>
    </>
  );
}

function Evidence({ card }: { card: Card }) {
  const [feedback, setFeedback] = useState("");
  useEffect(() => {
    if (!feedback) return;
    const timer = setTimeout(() => setFeedback(""), 2200);
    return () => clearTimeout(timer);
  }, [feedback]);
  async function copy() {
    try {
      await navigator.clipboard.writeText(
        [card.summary, card.source, card.url].join("\n"),
      );
      setFeedback("コピーしました");
    } catch {
      setFeedback("コピーできません");
    }
  }
  return (
    <article className="evidence">
      <div className="result-heading">
        <h2>Web検索の回答</h2>
        <span role="status">{feedback}</span>
        <button
          className="tool"
          onClick={copy}
          title="回答と出典をコピー"
          aria-label="回答と出典をコピー"
        >
          {feedback === "コピーしました" ? (
            <Check size={17} />
          ) : (
            <Copy size={16} />
          )}
        </button>
      </div>
      <p>{card.summary}</p>
      <h3>出典</h3>
      <a href={card.url} target="_blank" rel="noreferrer">
        <Globe size={23} strokeWidth={1.55} />
        <span className="source">
          {card.source}
          <small>{new URL(card.url).hostname}</small>
        </span>
        <ArrowUpRight size={16} aria-label="新しいタブで開く" />
      </a>
    </article>
  );
}

function Standby({ status }: { status: Status }) {
  const problem = problems[status];
  if (problem)
    return (
      <div className="center" role="alert">
        <CircleAlert className="warning" size={46} strokeWidth={1.5} />
        <h2>接続を確認してください</h2>
        <p>{problem}</p>
      </div>
    );
  if (active(status))
    return (
      <div className="center">
        <div className="wave" aria-hidden="true">
          {[
            4, 8, 14, 22, 10, 34, 52, 27, 14, 36, 64, 44, 19, 29, 47, 24, 12,
            20, 14, 8, 4,
          ].map((height, i) => (
            <i key={i} style={{ height, animationDelay: i * -0.31 + "s" }} />
          ))}
        </div>
        <h2>
          {status === "starting" ? "接続しています" : "質問を待っています"}
        </h2>
        <p>会議で質問が出ると、ここに回答と出典が表示されます。</p>
      </div>
    );
  return (
    <div className="center">
      <MeetingArt />
      <h2>{status === "wrongTab" ? "会議タブを選択" : "Google Meet で使う"}</h2>
      <p>
        Google Meet の会議タブで、ツールバーの Meet Docs
        アイコンをクリックしてください。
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
      className="project-picker center"
      onSubmit={(event) => {
        event.preventDefault();
        if (!loading) onStart(selected?.id ?? null);
      }}
    >
      <MeetingArt />
      <h2>会議の準備</h2>
      <p>
        会話の中の質問を Web で調べ、
        <br />
        回答と出典をここに表示します。
      </p>
      <div className="settings">
        <label htmlFor="codex-project">
          <Folder size={17} />
          Codex プロジェクト
        </label>
        <div className="picker">
          <select
            id="codex-project"
            value={selected?.id ?? ""}
            onChange={(event) => setSelectedId(event.target.value)}
            disabled={loading}
          >
            <option value="">
              {loading ? "読み込み中…" : "プロジェクトなし"}
            </option>
            {projects?.map((project) => (
              <option key={project.id} value={project.id}>
                {project.name}
              </option>
            ))}
          </select>
          <ChevronsUpDown size={16} aria-hidden="true" />
        </div>
        {projects?.length === 0 && <p>選択できるプロジェクトはありません。</p>}
        {projects === null && (
          <div className="retry">
            <p role="alert">一覧を取得できませんでした。</p>
            <button
              type="button"
              onClick={() => {
                setProjects(undefined);
                setAttempt(attempt + 1);
              }}
            >
              <RefreshCw size={12} />
              再読み込み
            </button>
          </div>
        )}
        {selected?.roots.map((path, index) => (
          <p key={index}>{path}</p>
        ))}
      </div>
      <button className="primary" type="submit" disabled={loading}>
        <Play size={13} fill="currentColor" />
        会議を開始
      </button>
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
  return (
    <main className="panel" data-status={status}>
      <header className="toolbar">
        <img src="icons/meet-48.png" width="32" height="32" alt="" />
        <div className="identity">
          <h1>Meet Docs</h1>
          <div role="status">
            <span className="indicator" />
            {labels[status]}
          </div>
        </div>
        {running ? (
          <button
            onClick={() => port?.postMessage({ stop: true })}
            className="stop"
          >
            <Square size={10} fill="currentColor" />
            停止
          </button>
        ) : (
          <Help />
        )}
      </header>
      {running && projectName && (
        <p className="meeting-project">
          <Folder size={15} aria-hidden="true" />
          <span>{projectName}</span>
        </p>
      )}
      <section className="workspace" aria-live="polite">
        {state.searching && card && (
          <div role="status" className="searching">
            <LoaderCircle size={15} />
            Web を検索中…
          </div>
        )}
        {status === "selecting" && meetingId ? (
          <ProjectPicker
            key={meetingId}
            onStart={(projectId) =>
              port?.postMessage({ start: meetingId, projectId })
            }
          />
        ) : card ? (
          <Evidence key={card.url + card.summary} card={card} />
        ) : state.searching ? (
          <div className="center">
            <Search className="magnifier" size={44} strokeWidth={1.6} />
            <h2>Web を検索中</h2>
            <p>回答の出典を確認しています。</p>
          </div>
        ) : (
          <Standby status={status} />
        )}
      </section>
      <footer>
        <LockKeyhole size={13} aria-hidden="true" />
        <span>
          音声はこの Mac で処理します。
          <br />
          検索語のみを Codex に送信します。
        </span>
      </footer>
    </main>
  );
}
createRoot(document.getElementById("root")!).render(<Panel />);
