// A voice note in a translucent folder, sized for the narrow side panel.
export function MeetingArt() {
  return (
    <svg className="meeting-art" viewBox="0 0 160 132" aria-hidden="true">
      <defs>
        <linearGradient id="back" x2="0" y2="1">
          <stop stopColor="var(--folder-mid)" />
          <stop offset="1" stopColor="var(--folder-deep)" />
        </linearGradient>
        <linearGradient id="note" x2=".2" y2="1">
          <stop stopColor="var(--color-white)" />
          <stop offset="1" stopColor="var(--paper)" />
        </linearGradient>
        <linearGradient id="glass" x2=".15" y2="1">
          <stop stopColor="var(--folder-light)" />
          <stop offset=".4" stopColor="var(--folder-mid)" />
          <stop offset="1" stopColor="var(--color-blue-500)" />
        </linearGradient>
        <linearGradient id="rim" x2=".5" y2="1">
          <stop stopColor="var(--color-white)" />
          <stop offset=".6" stopColor="var(--folder-edge)" stopOpacity=".5" />
          <stop offset="1" stopColor="var(--color-blue-600)" stopOpacity=".6" />
        </linearGradient>
        <filter id="lift" x="-40%" y="-40%" width="180%" height="190%">
          <feDropShadow
            dx="0"
            dy="4"
            stdDeviation="4"
            floodColor="var(--art-shadow)"
            floodOpacity=".2"
          />
        </filter>
      </defs>
      <g filter="url(#lift)">
        <path
          d="M17 99V36Q17 24 29 24H60Q66 24 71 30L76 35H126Q138 35 138 47V99Q138 111 126 111H29Q17 111 17 99Z"
          fill="url(#back)"
        />
        <g transform="rotate(-9 78 64)" filter="url(#lift)">
          <rect
            x="39"
            y="12"
            width="84"
            height="88"
            rx="10"
            fill="url(#note)"
            stroke="var(--color-white)"
          />
          <path
            d="M54 41v4m6-9v14m6-20v26m6-19v12m6-9v6m6-14v22m6-29v36m6-25v14m6-11v8m6-6v4"
            fill="none"
            stroke="url(#back)"
            strokeWidth="3.7"
            strokeLinecap="round"
          />
        </g>
        <path
          d="M15 63Q13 53 24 53H62Q68 53 73 58L78 62H133Q143 62 141 72L136 102Q135 111 125 111H30Q20 111 19 102Z"
          fill="url(#glass)"
          stroke="url(#rim)"
          strokeWidth="1.6"
        />
        <path
          d="M16 63Q15 54 24 54H62Q68 54 73 59L78 63H132Q140 63 140 69Q67 70 18 91Z"
          fill="var(--color-white)"
          opacity=".12"
        />
      </g>
      <g filter="url(#lift)">
        <path
          d="M125 104l16 16"
          stroke="var(--handle)"
          strokeWidth="10"
          strokeLinecap="round"
        />
        <path
          d="M125 103l16 16"
          stroke="url(#back)"
          strokeWidth="8"
          strokeLinecap="round"
        />
        <circle
          cx="112"
          cy="90"
          r="22"
          fill="var(--folder-deep)"
          fillOpacity=".55"
          stroke="var(--lens-edge)"
          strokeWidth="6"
        />
        <circle
          cx="112"
          cy="89"
          r="22"
          fill="url(#glass)"
          fillOpacity=".65"
          stroke="url(#note)"
          strokeWidth="5.5"
        />
        <path
          d="M96 88a16 16 0 0 1 22-14"
          stroke="var(--color-white)"
          strokeWidth="3"
          strokeLinecap="round"
          opacity=".62"
          fill="none"
        />
      </g>
    </svg>
  );
}
