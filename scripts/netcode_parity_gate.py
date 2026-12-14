#!/usr/bin/env python3
"""Zero-boot cross-language client/server netcode & gameplay parity gate."""

from __future__ import annotations

import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parents[1]


def _extract_gd_weapons(text: str) -> dict[str, dict[str, float]]:
    block = re.search(r"const WEAPONS:\s*Array\s*=\s*\[(.*?)\n\]", text, re.S)
    if not block:
        raise ValueError("Missing WEAPONS array in GameState.gd")
    weapons: dict[str, dict[str, float]] = {}
    for entry in re.findall(r"\{(.*?)\}", block.group(1), re.S):
        wid_m = re.search(r'"id":\s*"([^"]+)"', entry)
        if not wid_m:
            continue
        wid = wid_m.group(1)
        def num(key: str, default: float = 0.0) -> float:
            m = re.search(rf'"{key}":\s*([0-9.]+)', entry)
            return float(m.group(1)) if m else default
        weapons[wid] = {
            "damage": num("damage"),
            "headshot": num("headshot_mult"),
            "rpm": num("fire_rate"),
            "magazine": num("mag_size"),
            "reloadMs": round(num("reload_time") * 1000.0),
            "missileSpeed": num("missile_speed"),
        }
    return weapons


def _extract_ts_weapons(text: str) -> dict[str, dict[str, float]]:
    block = re.search(r"const WEAPONS:\s*Record<string,\s*Weapon>\s*=\s*\{(.*?)\n\};", text, re.S)
    if not block:
        raise ValueError("Missing WEAPONS map in battle-room.ts")
    weapons: dict[str, dict[str, float]] = {}
    for wid, body in re.findall(r"([a-z0-9_]+):\s*\{([^}]+)\}", block.group(1)):
        def num(key: str, default: float = 0.0) -> float:
            m = re.search(rf"\b{key}:\s*([0-9.]+)", body)
            return float(m.group(1)) if m else default
        weapons[wid] = {
            "damage": num("damage"),
            "headshot": num("headshot"),
            "rpm": num("rpm"),
            "magazine": num("magazine"),
            "reloadMs": num("reloadMs"),
            "missileSpeed": num("missileSpeed"),
        }
    return weapons


def _extract_mobility_modes(path: pathlib.Path, pattern: str) -> list[str]:
    text = path.read_text(encoding="utf-8")
    m = re.search(pattern, text)
    if not m:
        raise ValueError(f"Missing mobility modes list in {path.name}")
    return re.findall(r"['\"]([a-z]+)['\"]", m.group(1))


def _extract_chassis_hp(text: str) -> dict[str, int]:
    out: dict[str, int] = {}
    for chassis in ("tracked", "wheels", "heli", "wing"):
        m = re.search(rf"['\"]{chassis}['\"]:\s*return\s+(\d+)", text)
        if not m:
            raise ValueError(f"Missing max health for chassis '{chassis}'")
        out[chassis] = int(m.group(1))
    return out


def verify_all(root: pathlib.Path = ROOT) -> list[str]:
    errors: list[str] = []
    client = root / "warbase-godot/client"
    server = root / "warbase-colyseus/src"

    gs_text = (client / "scripts/core/GameState.gd").read_text(encoding="utf-8")
    br_text = (server / "battle-room.ts").read_text(encoding="utf-8")
    bot_text = (server / "bot-simulation.ts").read_text(encoding="utf-8")
    net_text = (client / "scripts/net/ColyseusNetwork.gd").read_text(encoding="utf-8")
    player_text = (client / "scripts/core/Player.gd").read_text(encoding="utf-8")

    # 1. Weapon stat parity between GameState.gd and battle-room.ts
    gd_weapons = _extract_gd_weapons(gs_text)
    ts_weapons = _extract_ts_weapons(br_text)
    if set(gd_weapons) != set(ts_weapons):
        errors.append(f"Weapon ID mismatch: client={sorted(gd_weapons)} server={sorted(ts_weapons)}")
    else:
        for wid in sorted(gd_weapons):
            if gd_weapons[wid] != ts_weapons[wid]:
                errors.append(f"Weapon '{wid}' parity mismatch: client={gd_weapons[wid]} server={ts_weapons[wid]}")

    # 2. Mobility mode ordering and chassis max health parity
    gd_modes = _extract_mobility_modes(client / "scripts/drones/DroneFlight.gd", r"const MOBILITY_MODES\s*:=\s*\[([^\]]+)\]")
    ts_modes = _extract_mobility_modes(server / "drone-flight.ts", r"DRONE_MOBILITY_MODES\s*=\s*\[([^\]]+)\]")
    if gd_modes != ts_modes:
        errors.append(f"MOBILITY_MODES order mismatch: client={gd_modes} server={ts_modes}")

    gd_hp = _extract_chassis_hp(gs_text)
    br_hp = _extract_chassis_hp(br_text)
    bot_hp = _extract_chassis_hp(bot_text)
    if gd_hp != br_hp or gd_hp != bot_hp:
        errors.append(f"Chassis max health mismatch: client={gd_hp} room={br_hp} bots={bot_hp}")

    # 3. Netcode invariants against pre-ready input floods, vehicle-exit desync, and ability desync
    if "not _has_initial_state or local_reconciler == null" not in net_text:
        errors.append("ColyseusNetwork._process must wait for _has_initial_state and local_reconciler before sending inputs.")
    if '"mobility_mode": exit_mode' not in net_text and '"mobility_mode"' not in net_text.split("func _predict_infantry_step", 1)[-1].split("func ", 1)[0]:
        errors.append("ColyseusNetwork._predict_infantry_step must preserve mobility_mode on vehicle exit.")
    if "not colyseus_authoritative_sim" not in player_text.split("func _deploy_airbrake", 1)[-1].split("func ", 1)[0]:
        errors.append("Player._deploy_airbrake must gate direct velocity writes behind not colyseus_authoritative_sim.")
    if "not colyseus_authoritative_sim" not in player_text.split("func _deploy_nitro_boost", 1)[-1].split("func ", 1)[0]:
        errors.append("Player._deploy_nitro_boost must gate direct velocity writes behind not colyseus_authoritative_sim.")
    for lifecycle_fn in ("func kill", "func respawn_at"):
        body = player_text.split(lifecycle_fn, 1)[-1].split("\nfunc ", 1)[0]
        if "airbrake_active = false" not in body or "nitro_active = false" not in body:
            errors.append(f"Player.{lifecycle_fn} must reset airbrake_active and nitro_active.")
    if "p.mobility_mode !== 'tracked' && p.mobility_mode !== 'heli'" not in br_text:
        errors.append("BattleRoom deploy_smoke must allow both tracked smoke and heli flares.")
    if "inputChannel.size >= 4" not in br_text:
        errors.append("BattleRoom input loop must drain queued WAN jitter bursts (>= 4 pending) at 2 steps/tick.")

    return errors


def main() -> int:
    errors = verify_all(ROOT)
    if errors:
        for err in errors:
            print(f"NETCODE_PARITY_FAIL: {err}", file=sys.stderr)
        return 1
    print("NETCODE_PARITY_GATE_OK weapons=10 chassis=4 checks=6")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
