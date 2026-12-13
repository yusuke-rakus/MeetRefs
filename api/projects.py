"""Read the projects registered with the local Codex App Server."""

import asyncio
import shutil
from contextlib import asynccontextmanager
from dataclasses import dataclass
from pathlib import Path

from .connectors import Disconnected, app_server, rpc


@dataclass(frozen=True)
class Project:
    id: str
    name: str
    roots: tuple[str, ...]


def valid_project_id(value: object) -> bool:
    return isinstance(value, str) and 0 < len(value) <= 256 and value.isprintable()


def project_from_record(record) -> Project | None:
    project_id, name = record["id"], record["name"]
    roots = tuple(root["path"] for root in record["roots"])
    if (
        not valid_project_id(project_id)
        or not isinstance(name, str)
        or not name.strip()
        or not all(isinstance(path, str) and Path(path).is_absolute() for path in roots)
    ):
        raise ValueError
    if not roots:
        return None
    return Project(project_id, name, roots)


@asynccontextmanager
async def project_server():
    binary = shutil.which("codex")
    if not binary:
        raise Disconnected
    try:
        async with asyncio.timeout(6), app_server(binary, experimental=True) as proc:
            yield proc
    except (OSError, TimeoutError, ValueError, TypeError, KeyError, AttributeError) as exc:
        raise Disconnected from exc


async def list_projects() -> list[Project]:
    projects = []
    cursor = None
    request_id = 2
    async with project_server() as proc:
        while True:
            page = await rpc(proc, request_id, "project/list", {"cursor": cursor, "limit": 100})
            for record in page["data"]:
                if project := project_from_record(record):
                    projects.append(project)
            cursor = page["nextCursor"]
            if cursor is None:
                return projects
            if not isinstance(cursor, str) or not cursor:
                raise ValueError
            request_id += 1


async def read_project(project_id: str) -> Project:
    async with project_server() as proc:
        result = await rpc(proc, 2, "project/read", {"projectId": project_id})
        project = project_from_record(result["project"])
        if project is None or project.id != project_id:
            raise Disconnected
        return project
