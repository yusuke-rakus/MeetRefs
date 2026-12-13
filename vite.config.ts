import tailwindcss from "@tailwindcss/vite";
import { randomBytes } from "node:crypto";
import { mkdirSync, writeFileSync, readFileSync, existsSync } from "node:fs";
import { defineConfig } from "vite";

mkdirSync(".local", { recursive: true, mode: 0o700 });
const keyPath = ".local/pair";
if (!existsSync(keyPath))
  writeFileSync(keyPath, randomBytes(32).toString("hex"), {
    mode: 0o600,
    flag: "wx",
  });

export default defineConfig({
  plugins: [tailwindcss()],
  define: { __PAIR__: JSON.stringify(readFileSync(keyPath, "utf8")) },
  build: {
    target: "chrome116",
    rolldownOptions: {
      input: {
        panel: "index.html",
        worker: "src/worker.ts",
        memo: "memo.html",
        webDemo: "web-demo.html",
        offscreen: "offscreen.html",
      },
      output: { entryFileNames: "[name].js" },
    },
  },
});
