from http.server import BaseHTTPRequestHandler, HTTPServer
import json
from pathlib import Path
import sys
import tempfile
import threading
import unittest
from urllib.parse import unquote

SCRIPTS_DIR = Path(__file__).resolve().parents[2] / "scripts"
if str(SCRIPTS_DIR) not in sys.path:
    sys.path.insert(0, str(SCRIPTS_DIR))

import publish_cnb_release as cnb  # noqa: E402


class _FakeCnbState:
    def __init__(self) -> None:
        self.releases_by_tag: dict[str, dict] = {}
        self.put_uploads: dict[str, bytes] = {}
        self.put_auth_headers: list[str | None] = []
        self.verified_paths: list[str] = []
        self.patched_ids: list[str] = []


class PublishCnbReleaseTest(unittest.TestCase):
    def setUp(self):
        self.state = _FakeCnbState()
        state = self.state

        class Handler(BaseHTTPRequestHandler):
            def log_message(self, format, *args):
                pass

            def _send_json(self, code: int, obj: dict):
                body = json.dumps(obj).encode("utf-8")
                self.send_response(code)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)

            def do_GET(self):
                if self.headers.get("Authorization") != "Bearer test-token":
                    self._send_json(401, {"errmsg": "unauthorized"})
                    return
                prefix = "/ceozero/eSIM-Matrix/-/releases/tags/"
                if self.path.startswith(prefix):
                    tag = unquote(self.path[len(prefix):])
                    rel = state.releases_by_tag.get(tag)
                    if rel is None:
                        self._send_json(404, {"errmsg": "not found"})
                    else:
                        self._send_json(200, rel)
                    return
                self._send_json(404, {"errmsg": "unknown GET"})

            def do_POST(self):
                if self.headers.get("Authorization") != "Bearer test-token":
                    self._send_json(401, {"errmsg": "unauthorized"})
                    return
                length = int(self.headers.get("Content-Length") or "0")
                raw = self.rfile.read(length) if length > 0 else b""
                body = json.loads(raw.decode("utf-8")) if raw else {}

                if self.path == "/ceozero/eSIM-Matrix/-/releases":
                    tag = body["tag_name"]
                    rel = {
                        "id": "rel-100",
                        "tag_name": tag,
                        "name": body["name"],
                        "body": body["body"],
                        "assets": [],
                    }
                    state.releases_by_tag[tag] = rel
                    self._send_json(201, rel)
                    return

                if self.path == "/ceozero/eSIM-Matrix/-/releases/rel-100/asset-upload-url":
                    asset_name = body["asset_name"]
                    base = f"http://127.0.0.1:{self.server.server_port}"
                    self._send_json(
                        201,
                        {
                            "upload_url": f"{base}/presigned/{asset_name}",
                            "verify_url": f"/ceozero/eSIM-Matrix/-/releases/rel-100/asset-upload-confirmation/tok123/{asset_name}",
                            "expires_in_sec": 600,
                        },
                    )
                    return

                if "/asset-upload-confirmation/tok123/" in self.path:
                    asset_name = self.path.rsplit("/", 1)[-1]
                    state.verified_paths.append(self.path)
                    for rel in state.releases_by_tag.values():
                        rel["assets"] = [a for a in rel["assets"] if a["name"] != asset_name]
                        rel["assets"].append(
                            {
                                "name": asset_name,
                                "browser_download_url": f"https://cnb.cool/ceozero/eSIM-Matrix/-/releases/download/{rel['tag_name']}/{asset_name}",
                            }
                        )
                    self._send_json(200, {"ok": True})
                    return

                self._send_json(404, {"errmsg": f"unknown POST {self.path}"})

            def do_PATCH(self):
                if self.headers.get("Authorization") != "Bearer test-token":
                    self._send_json(401, {"errmsg": "unauthorized"})
                    return
                length = int(self.headers.get("Content-Length") or "0")
                body = json.loads(self.rfile.read(length).decode("utf-8"))
                state.patched_ids.append(self.path)
                rel = next(iter(state.releases_by_tag.values()))
                rel["name"] = body["name"]
                rel["body"] = body["body"]
                self._send_json(200, rel)

            def do_PUT(self):
                state.put_auth_headers.append(self.headers.get("Authorization"))
                length = int(self.headers.get("Content-Length") or "0")
                data = self.rfile.read(length)
                asset_name = self.path.rsplit("/", 1)[-1]
                state.put_uploads[asset_name] = data
                self.send_response(200)
                self.end_headers()

        self.server = HTTPServer(("127.0.0.1", 0), Handler)
        self.thread = threading.Thread(target=self.server.serve_forever, daemon=True)
        self.thread.start()

        def _cleanup_server() -> None:
            self.server.shutdown()
            self.thread.join(timeout=5)
            self.server.server_close()

        self.addCleanup(_cleanup_server)
        self.api_base = f"http://127.0.0.1:{self.server.server_port}"

        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)

    def test_creates_release_uploads_presigned_without_bearer_and_verifies(self):
        apk = Path(self.temp.name) / "app.apk"
        feed = Path(self.temp.name) / "privileged_update_feed.json"
        apk.write_bytes(b"apk-binary-payload")
        feed.write_text('{"android":{}}\n', encoding="utf-8")

        rel = cnb.publish_release(
            repo="ceozero/eSIM-Matrix",
            token="test-token",
            tag="v1.4.9+155",
            target_commitish="abc1234",
            title="eSIM-Matrix v1.4.9+155",
            body="Release notes",
            files=[apk, feed],
            api_base=self.api_base,
        )

        self.assertEqual(rel["tag_name"], "v1.4.9+155")
        self.assertEqual(len(rel["assets"]), 2)
        self.assertEqual(self.state.put_uploads["app.apk"], b"apk-binary-payload")
        # Presigned PUT must NOT carry CNB's Authorization header
        self.assertEqual(self.state.put_auth_headers, [None, None])
        self.assertEqual(len(self.state.verified_paths), 2)

        # Second publish for same tag updates via PATCH idempotently
        cnb.publish_release(
            repo="ceozero/eSIM-Matrix",
            token="test-token",
            tag="v1.4.9+155",
            target_commitish="abc1234",
            title="eSIM-Matrix v1.4.9+155 updated",
            body="Updated notes",
            files=[apk],
            api_base=self.api_base,
        )
        self.assertEqual(len(self.state.patched_ids), 1)


if __name__ == "__main__":
    unittest.main()
