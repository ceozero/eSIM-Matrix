#!/usr/bin/env python3
"""Create or update a CNB (cnb.cool) Release and upload all release assets.

Uses CNB's OpenAPI (`https://api.cnb.cool`) 3-step presigned upload protocol:
  1. Ensure Release exists for `tag_name` (`GET /tags/{tag}` -> `PATCH` or `POST`).
  2. For each file:
       a. `POST /{repo}/-/releases/{release_id}/asset-upload-url` (`overwrite: true, ttl: 0`)
       b. `PUT <upload_url>` streaming raw file bytes (without CNB Bearer header)
       c. `POST <verify_url>` with CNB Bearer token to finalize attachment
"""

from __future__ import annotations

import argparse
import json
import os
from pathlib import Path
import sys
import time
import urllib.error
from urllib.parse import quote, urljoin
import urllib.request

DEFAULT_API_BASE = "https://api.cnb.cool"


class CnbApiError(RuntimeError):
    def __init__(self, status: int, message: str) -> None:
        super().__init__(f"CNB API HTTP {status}: {message}")
        self.status = status
        self.message = message


def _api_request(
    *,
    api_base: str,
    token: str,
    method: str,
    path_or_url: str,
    payload: dict | None = None,
    timeout: int = 30,
) -> tuple[int, dict | list | str]:
    url = (
        path_or_url
        if path_or_url.startswith(("http://", "https://"))
        else urljoin(api_base.rstrip("/") + "/", path_or_url.lstrip("/"))
    )
    headers = {
        "Authorization": f"Bearer {token}",
        "Accept": "application/vnd.cnb.api+json",
        "User-Agent": "eSIM-Matrix-CI",
    }
    data: bytes | None = None
    if payload is not None:
        data = json.dumps(payload, ensure_ascii=False).encode("utf-8")
        headers["Content-Type"] = "application/json"
    elif method.upper() in ("POST", "PUT", "PATCH"):
        data = b""

    req = urllib.request.Request(url, data=data, headers=headers, method=method.upper())
    try:
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            raw = resp.read().decode("utf-8", errors="replace").strip()
            if not raw:
                return resp.status, {}
            try:
                return resp.status, json.loads(raw)
            except json.JSONDecodeError:
                return resp.status, raw
    except urllib.error.HTTPError as exc:
        try:
            body = exc.read().decode("utf-8", errors="replace").strip()
        finally:
            exc.close()
        raise CnbApiError(exc.code, body[:500]) from exc


def _put_presigned_file(upload_url: str, file_path: Path, timeout: int = 300) -> int:
    size = file_path.stat().st_size
    headers = {
        "Content-Type": "application/octet-stream",
        "Content-Length": str(size),
        "User-Agent": "eSIM-Matrix-CI",
    }
    with file_path.open("rb") as stream:
        req = urllib.request.Request(
            upload_url,
            data=stream,
            headers=headers,
            method="PUT",
        )
        try:
            with urllib.request.urlopen(req, timeout=timeout) as resp:
                resp.read()
                return resp.status
        except urllib.error.HTTPError as exc:
            try:
                body = exc.read().decode("utf-8", errors="replace").strip()
            finally:
                exc.close()
            raise CnbApiError(exc.code, f"presigned PUT failed: {body[:500]}") from exc


def _with_retry(fn, *, attempts: int = 3, delay_sec: float = 2.0):
    last_err: Exception | None = None
    for attempt in range(1, attempts + 1):
        try:
            return fn()
        except CnbApiError as exc:
            if 400 <= exc.status < 500 and exc.status not in (408, 429):
                raise
            last_err = exc
        except Exception as exc:
            last_err = exc
        if attempt < attempts:
            time.sleep(delay_sec * attempt)
    assert last_err is not None
    raise last_err


def ensure_release(
    *,
    api_base: str,
    repo: str,
    token: str,
    tag: str,
    target_commitish: str,
    title: str,
    body: str,
) -> dict:
    clean_repo = repo.strip().strip("/")
    encoded_tag = quote(tag, safe="")

    existing: dict | None = None
    try:
        _, res = _with_retry(
            lambda: _api_request(
                api_base=api_base,
                token=token,
                method="GET",
                path_or_url=f"/{clean_repo}/-/releases/tags/{encoded_tag}",
            )
        )
        if isinstance(res, dict) and res.get("id"):
            existing = res
    except CnbApiError as exc:
        if exc.status != 404:
            raise

    if existing is not None:
        release_id = str(existing["id"])
        _, updated = _with_retry(
            lambda: _api_request(
                api_base=api_base,
                token=token,
                method="PATCH",
                path_or_url=f"/{clean_repo}/-/releases/{release_id}",
                payload={
                    "name": title,
                    "body": body,
                    "draft": False,
                    "prerelease": False,
                    "make_latest": "true",
                },
            )
        )
        return updated if isinstance(updated, dict) and updated.get("id") else existing

    _, created = _with_retry(
        lambda: _api_request(
            api_base=api_base,
            token=token,
            method="POST",
            path_or_url=f"/{clean_repo}/-/releases",
            payload={
                "tag_name": tag,
                "target_commitish": target_commitish,
                "name": title,
                "body": body,
                "draft": False,
                "prerelease": False,
                "make_latest": "true",
            },
        )
    )
    if not isinstance(created, dict) or not created.get("id"):
        raise RuntimeError(f"CNB create release returned unexpected body: {created!r}")
    return created


def upload_release_asset(
    *,
    api_base: str,
    repo: str,
    token: str,
    release_id: str,
    file_path: Path,
) -> None:
    clean_repo = repo.strip().strip("/")
    size = file_path.stat().st_size
    if size <= 0:
        raise ValueError(f"Cannot upload empty file: {file_path}")

    def _do_upload() -> None:
        _, ticket = _api_request(
            api_base=api_base,
            token=token,
            method="POST",
            path_or_url=f"/{clean_repo}/-/releases/{release_id}/asset-upload-url",
            payload={
                "asset_name": file_path.name,
                "size": size,
                "overwrite": True,
                "ttl": 0,
            },
        )
        if not isinstance(ticket, dict):
            raise RuntimeError(f"Unexpected asset-upload-url response: {ticket!r}")
        upload_url = str(ticket.get("upload_url") or "").strip()
        verify_url = str(ticket.get("verify_url") or "").strip()
        if not upload_url or not verify_url:
            raise RuntimeError(f"Missing upload_url or verify_url in ticket: {ticket!r}")

        _put_presigned_file(upload_url, file_path)
        _api_request(
            api_base=api_base,
            token=token,
            method="POST",
            path_or_url=verify_url,
            timeout=60,
        )

    _with_retry(_do_upload, attempts=3, delay_sec=2.0)


def publish_release(
    *,
    repo: str,
    token: str,
    tag: str,
    target_commitish: str,
    title: str,
    body: str,
    files: list[Path],
    api_base: str = DEFAULT_API_BASE,
) -> dict:
    if not token.strip():
        raise ValueError("CNB_TOKEN is required")
    if not files:
        raise ValueError("At least one asset file is required")
    for p in files:
        if not p.is_file():
            raise FileNotFoundError(f"Release asset not found: {p}")

    rel = ensure_release(
        api_base=api_base,
        repo=repo,
        token=token,
        tag=tag,
        target_commitish=target_commitish,
        title=title,
        body=body,
    )
    release_id = str(rel["id"])
    print(f"CNB release ready: id={release_id} tag={tag}")

    for path in files:
        print(f"Uploading {path.name} ({path.stat().st_size} bytes) to CNB...")
        upload_release_asset(
            api_base=api_base,
            repo=repo,
            token=token,
            release_id=release_id,
            file_path=path,
        )
        print(f"Uploaded & verified: {path.name}")

    encoded_tag = quote(tag, safe="")
    clean_repo = repo.strip().strip("/")
    _, refreshed = _api_request(
        api_base=api_base,
        token=token,
        method="GET",
        path_or_url=f"/{clean_repo}/-/releases/tags/{encoded_tag}",
    )
    return refreshed if isinstance(refreshed, dict) else rel


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--repo", required=True, help="CNB repo slug, e.g. ceozero/eSIM-Matrix")
    parser.add_argument("--tag", required=True, help="Git tag name, e.g. v1.4.9+155")
    parser.add_argument("--target", default="main", help="Target commitish (SHA or branch)")
    parser.add_argument("--title", required=True, help="Release title")
    parser.add_argument("--notes", default="", help="Release markdown description")
    parser.add_argument("--notes-file", type=Path, default=None)
    parser.add_argument("--dir", type=Path, default=None, help="Upload all regular files in directory")
    parser.add_argument("--file", type=Path, action="append", default=[])
    parser.add_argument("--api-base", default=DEFAULT_API_BASE)
    args = parser.parse_args()

    token = os.environ.get("CNB_TOKEN", "").strip()
    if not token:
        print("CNB_TOKEN is not set", file=sys.stderr)
        sys.exit(2)

    notes = args.notes
    if args.notes_file and args.notes_file.is_file():
        notes = args.notes_file.read_text(encoding="utf-8").strip()

    files: list[Path] = list(args.file)
    if args.dir is not None:
        files.extend(sorted(p for p in args.dir.iterdir() if p.is_file()))

    release = publish_release(
        repo=args.repo,
        token=token,
        tag=args.tag,
        target_commitish=args.target,
        title=args.title,
        body=notes,
        files=files,
        api_base=args.api_base,
    )
    assets = release.get("assets") or []
    print(f"CNB release published ({len(assets)} assets):")
    for asset in assets:
        if isinstance(asset, dict):
            print(
                f"  - {asset.get('name')}: "
                f"{asset.get('browser_download_url') or asset.get('url') or ''}"
            )


if __name__ == "__main__":
    main()
