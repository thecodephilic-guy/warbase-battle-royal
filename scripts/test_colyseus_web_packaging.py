import json
import pathlib
import re
import subprocess
import sys
import tempfile
import unittest

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
REPO_ROOT = pathlib.Path(__file__).resolve().parents[1]

from package_colyseus_web_candidate import (
    SDK_WASM_ASSET,
    SDK_WASM_RUNTIME_PATH,
    configure_gdextension_runtime,
    copy_renamed_assets,
    render_packaged_html,
)


class ColyseusWebPackagingTests(unittest.TestCase):
    def test_crazygames_shell_implements_sdk_v3_and_executes_cleanly(self):
        shell_path = REPO_ROOT / "warbase-godot/client/web/crazygames_shell.html"
        html = shell_path.read_text(encoding="utf-8")
        for required in [
            "https://sdk.crazygames.com/crazygames-sdk-v3.js",
            "window.CrazyGames.SDK.init()",
            "loadingStart",
            "loadingStop",
            "gameplayStart",
            "gameplayStop",
            "happytime",
            "requestAd",
            "updateRoom",
            "inviteLink",
            "showInviteButton",
            "hideInviteButton",
            "getInviteParam",
            "addSettingsChangeListener",
            "muteAudio",
            "disableChat",
            "contextmenu",
            "dragstart",
        ]:
            self.assertIn(required, html)

        presets = (REPO_ROOT / "warbase-godot/client/export_presets.cfg").read_text(encoding="utf-8")
        self.assertIn('html/custom_html_shell="res://web/crazygames_shell.html"', presets)
        self.assertIn("variant/thread_support=false", presets)
        self.assertIn("progressive_web_app/ensure_cross_origin_isolation_headers=false", presets)

        # Extract the _warbaseCrazy script block and execute it in Node against a mock CrazyGames SDK v3
        scripts = re.findall(r"<script>(.*?)</script>", html, flags=re.S)
        bridge_js = next((s for s in scripts if "window._warbaseCrazy" in s), "")
        self.assertTrue(bridge_js, "Missing window._warbaseCrazy bridge script")

        harness = f"""
        const events = [];
        let listener = null;
        const noop = () => {{}};
        globalThis.window = {{
          location: {{ search: '?roomId=squad-alpha&map=canyon&muteAudio=true&disableChat=false' }},
          addEventListener: noop,
          CrazyGames: {{
            SDK: {{
              init: async () => {{ events.push('init'); }},
              game: {{
                settings: {{ muteAudio: true, disableChat: true }},
                addSettingsChangeListener: (fn) => {{ listener = fn; events.push('addSettings'); }},
                removeSettingsChangeListener: noop,
                loadingStart: () => events.push('loadingStart'),
                loadingStop: () => events.push('loadingStop'),
                gameplayStart: () => events.push('gameplayStart'),
                gameplayStop: () => events.push('gameplayStop'),
                happytime: () => events.push('happytime'),
                getInviteParam: async (k) => ({{ roomId: 'squad-alpha', map: 'canyon' }}[k] || null),
                updateRoom: (o) => events.push('updateRoom:' + o.roomId + ':' + o.isJoinable),
                inviteLink: async (o) => 'https://crazygames.com/game/warbase?roomId=' + o.roomId,
                showInviteButton: (o) => events.push('showInvite:' + o.roomId),
                hideInviteButton: () => events.push('hideInvite'),
              }},
              ad: {{
                requestAd: (kind, cbs) => {{
                  events.push('requestAd:' + kind);
                  cbs.adStarted();
                  cbs.adFinished();
                }}
              }}
            }}
          }}
        }};
        globalThis.document = {{ addEventListener: noop }};
        {bridge_js}
        (async () => {{
          const bridge = window._warbaseCrazy;
          if (!bridge.isAvailable()) throw new Error('Bridge not available');
          let settingsSeen = [];
          bridge.setSettingsCallback((m, c) => settingsSeen.push([m, c]));
          let invitesSeen = [];
          bridge.loadInviteParams((r, m) => invitesSeen.push([r, m]));
          bridge.gameplayStart();
          bridge.happytime();
          bridge.updateRoom('squad-alpha', true, 'canyon');
          bridge.showInviteButton('squad-alpha', 'canyon');
          let linkUrl = '';
          bridge.inviteLink('squad-alpha', 'canyon', (u) => {{ linkUrl = u; }});
          let adLifecycle = [];
          bridge.requestAd('midgame', () => adLifecycle.push('start'), () => adLifecycle.push('finish'), (e) => adLifecycle.push('err:' + e));
          bridge.hideInviteButton();
          bridge.loadingStop();
          await new Promise((r) => setTimeout(r, 30));
          if (listener) listener({{ muteAudio: false, disableChat: true }});
          await new Promise((r) => setTimeout(r, 10));
          console.log(JSON.stringify({{ events, settingsSeen, invitesSeen, linkUrl, adLifecycle }}));
        }})();
        """
        res = subprocess.run(["node", "-e", harness], capture_output=True, text=True, check=True)
        payload = json.loads(res.stdout.strip().splitlines()[-1])
        self.assertIn("init", payload["events"])
        self.assertIn("loadingStart", payload["events"])
        self.assertIn("loadingStop", payload["events"])
        self.assertIn("gameplayStart", payload["events"])
        self.assertIn("happytime", payload["events"])
        self.assertIn("updateRoom:squad-alpha:true", payload["events"])
        self.assertIn("showInvite:squad-alpha", payload["events"])
        self.assertIn("hideInvite", payload["events"])
        self.assertIn("requestAd:midgame", payload["events"])
        self.assertEqual(payload["adLifecycle"], ["start", "finish"])
        self.assertEqual(payload["linkUrl"], "https://crazygames.com/game/warbase?roomId=squad-alpha")
        self.assertIn(["squad-alpha", "canyon"], payload["invitesSeen"])
        self.assertIn([False, True], payload["settingsSeen"])

    def test_loader_preserves_the_original_sdk_basename(self):
        config = {"executable": "index", "mainPack": "index.pck", "gdextensionLibs": [SDK_WASM_ASSET]}
        renames = {"index.js": "engine-aabbccdd.js", "index.pck": "game-aabbccdd.pck", SDK_WASM_ASSET: SDK_WASM_ASSET}
        configure_gdextension_runtime(config, renames)

        self.assertEqual(config["gdextensionLibs"], [SDK_WASM_RUNTIME_PATH])
        self.assertEqual(renames[SDK_WASM_ASSET], SDK_WASM_RUNTIME_PATH)
        self.assertEqual(SDK_WASM_RUNTIME_PATH, SDK_WASM_ASSET)

    def test_html_uses_sdk_basename_once_and_preserves_other_hashed_names(self):
        html = '<script src="index.js"></script><script>const GODOT_CONFIG = {"executable":"index","mainPack":"index.pck","fileSizes":{"index.pck":10},"gdextensionLibs":["libcolyseus_godot.web.wasm32.release.wasm"]};</script>'
        match = re.search(r"const GODOT_CONFIG = (\{.*?\});", html, re.S)
        config = json.loads(match.group(1))
        renames = {"index.js": "engine-aabbccdd.js", "index.pck": "game-aabbccdd.pck", SDK_WASM_ASSET: SDK_WASM_ASSET}
        configure_gdextension_runtime(config, renames)
        rendered = render_packaged_html(html, config, match, renames)
        new_config = json.loads(re.search(r"const GODOT_CONFIG = (\{.*?\});", rendered, re.S).group(1))

        self.assertEqual(new_config["gdextensionLibs"], [SDK_WASM_RUNTIME_PATH])
        self.assertEqual(rendered.count(SDK_WASM_RUNTIME_PATH), 1)
        self.assertIn('src="engine-aabbccdd.js"', rendered)
        self.assertEqual(new_config["mainPack"], "game-aabbccdd.pck")

    def test_packager_copies_sdk_to_preload_basename(self):
        with tempfile.TemporaryDirectory() as temp:
            root = pathlib.Path(temp)
            source, output = root / "source", root / "output"
            source.mkdir()
            (source / SDK_WASM_ASSET).write_bytes(b"external sdk wasm")
            copy_renamed_assets(source, output, {SDK_WASM_ASSET: SDK_WASM_RUNTIME_PATH})

            self.assertEqual((output / SDK_WASM_RUNTIME_PATH).read_bytes(), b"external sdk wasm")


if __name__ == "__main__":
    unittest.main()
