#!/usr/bin/env python3
"""Contract tests verifying frontend Web and backend Colyseus containers stay decoupled."""

import pathlib
import subprocess
import unittest

REPO_ROOT = pathlib.Path(__file__).resolve().parents[1]


class SplitContainerArchitectureTests(unittest.TestCase):
    def test_backend_container_excludes_frontend_assets(self):
        dockerfile = (REPO_ROOT / "warbase-colyseus/Dockerfile.backend").read_text(encoding="utf-8")
        compose = (REPO_ROOT / "warbase-colyseus/deploy/compose.backend.yml").read_text(encoding="utf-8")

        self.assertNotIn("candidate-static", dockerfile)
        self.assertNotIn("STATIC_DIR", dockerfile)
        self.assertNotIn("STATIC_DIR", compose)
        self.assertIn("warbase-colyseus-backend", compose)

    def test_frontend_container_isolates_static_assets_and_nginx_rules(self):
        dockerfile = (REPO_ROOT / "warbase-godot/deploy/Dockerfile.web").read_text(encoding="utf-8")
        compose = (REPO_ROOT / "warbase-godot/deploy/compose.web.yml").read_text(encoding="utf-8")
        nginx_conf = (REPO_ROOT / "warbase-godot/deploy/web.nginx.conf").read_text(encoding="utf-8")

        self.assertIn("warbase-godot/client/candidate-static/", dockerfile)
        self.assertNotIn("warbase-colyseus/src", dockerfile)
        self.assertIn("warbase-web", compose)
        self.assertNotIn("admission", compose)
        self.assertIn("application/wasm wasm;", nginx_conf)
        self.assertIn("gzip_static on;", nginx_conf)
        self.assertIn("location = /optional-maps.json", nginx_conf)
        self.assertIn("gzip_static off;", nginx_conf)
        self.assertIn("no-transform", nginx_conf)
        self.assertIn("location ~* ^/map-", nginx_conf)
        self.assertIn("Cross-Origin-Opener-Policy", nginx_conf)

    def test_gateway_splits_web_and_backend_upstreams_and_shell_scripts_parse(self):
        gateway_conf = (REPO_ROOT / "warbase-colyseus/deploy/gateway.conf").read_text(encoding="utf-8")
        entrypoint = (REPO_ROOT / "warbase-colyseus/deploy/gateway-entrypoint.sh").read_text(encoding="utf-8")
        compose_gw = (REPO_ROOT / "warbase-colyseus/deploy/compose.gateway.yml").read_text(encoding="utf-8")

        self.assertIn("WARBASE_WEB_UPSTREAM", gateway_conf)
        self.assertIn("WARBASE_COMBAT_UPSTREAM", gateway_conf)
        self.assertIn("$web_upstream", gateway_conf)
        self.assertIn("$combat_upstream", gateway_conf)
        self.assertIn("WARBASE_WEB_UPSTREAM", entrypoint)
        self.assertIn("WARBASE_WEB_UPSTREAM", compose_gw)

        for script in (
            REPO_ROOT / "warbase-colyseus/deploy/gateway-entrypoint.sh",
            REPO_ROOT / "scripts/build_web_image.sh",
            REPO_ROOT / "scripts/build_backend_image.sh",
        ):
            subprocess.run(["sh", "-n", str(script)], check=True)


if __name__ == "__main__":
    unittest.main()
