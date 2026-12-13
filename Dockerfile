FROM node:24.22.2-bookworm-slim AS node

FROM node AS extension
WORKDIR /app
COPY package.json pnpm-lock.yaml ./
RUN npm install --global "$(node -p 'require("./package.json").packageManager')" \
    && pnpm install --frozen-lockfile
COPY *.html tsconfig.json vite.config.ts eslint.config.js ./
COPY src/ src/
COPY public/ public/
# Vite reads or creates the local pairing key only when Compose runs this service.
CMD ["pnpm", "build"]

FROM python:3.12-slim-bookworm AS api
WORKDIR /app
ENV PYTHONDONTWRITEBYTECODE=1
COPY requirements.lock ./
RUN pip install --no-cache-dir -r requirements.lock
COPY api/ api/
COPY public/manifest.json public/
ENTRYPOINT ["python", "-m", "api.server", "--container"]
