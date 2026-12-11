#!/usr/bin/env python3
"""Closed-loop online feedback harvester for WarBase optimization rules.

Fetches community discussions from multiple game-dev forums (Reddit, Discourse/Godot
Forum, Hacker News, GitHub issues/discussions, or generic HTML articles/blogs) or
local text notes, maps signals against scripts/perf_kb.json, surfaces unautomated
gaps, and optionally records entries into the knowledge base.
"""

from __future__ import annotations

import argparse
import datetime
import html
import json
import pathlib
import re
import urllib.parse
import urllib.request
from typing import Any


ROOT = pathlib.Path(__file__).resolve().parents[1]
KB_PATH = pathlib.Path(__file__).resolve().with_name("perf_kb.json")
PLAYBOOK_PATH = ROOT / "docs/HYPER_OPTIMIZATION_PLAYBOOK.md"

TOPIC_EXTRACTORS: tuple[tuple[str, tuple[str, ...], str | None, str], ...] = (
    ("occlusion", ("occluder", "occlusion culling", "hidden surface", "backface"), "PERF-CFG-003", "Hardware/scene occlusion & backface culling"),
    ("resolution-scale", ("render scale", "resolution scale", "scaling_3d", "metalfx", "fsr"), "PERF-GPU-004", "3D viewport render scaling on HiDPI screens"),
    ("fps-cap", ("max_fps", "fps cap", "low_processor", "thermal", "battery", "menu fps"), "PERF-CFG-004", "Menu/idle frame cap & thermal protection"),
    ("hot-loop-search", ("find_child", "find_children", "get_nodes_in_group", "_process"), "PERF-CPU-001", "Avoid tree queries inside per-frame loops"),
    ("sync-load", ("resource loader", "load_threaded", "synchronous load", "freeze on spawn"), "PERF-CPU-002", "Threaded or preloaded resource loading"),
    ("allocations", ("duplicate(true)", "allocation", "garbage collection", "gc", "object pool", "pool", "string concatenation"), "PERF-CPU-003", "Object pooling & zero-allocation hot loops"),
    ("ui-redraw", ("queue_redraw", "font shaping", "hud update", "dirty check"), "PERF-CPU-004", "Dirty-checked UI & canvas redraws"),
    ("screen-shader", ("hint_screen_texture", "screen_texture", "copy_to_fb"), "PERF-GPU-001", "Gate screen-copy shaders on mobile/TBDR GPUs"),
    ("env-postfx", ("sdfgi", "ssil", "ssr", "volumetric fog", "ssao", "glow"), "PERF-GPU-003", "Gate Forward+-only post-FX off Web/iGPU defaults"),
    ("multimesh", ("multimesh", "instancing", "gpu instancing", "draw call", "draw calls"), "PERF-GPU-005", "Batch repetitive props/particles via MultiMeshInstance3D"),
    ("shadow-casters", ("cast shadows", "cast_shadow", "shadow caster", "shadow map", "csm", "cascade"), "PERF-GPU-006", "Disable shadows on small FX/props and cap CSM splits"),
    ("audio-polyphony", ("polyphony", "max_polyphony", "audio voice", "concurrent sound", "audio stutter"), "PERF-AUD-001", "Bound audio voice pools and 3D emitter distance"),
    ("web-bundle", ("50 mb", "download size", "pck size", "brotli", "crazygames", "sharedarraybuffer"), "PERF-WEB-001", "Keep initial WebGL bundle lean and single-threaded"),
    ("shader-prewarm", ("shader compilation", "shader stutter", "pipeline", "ubershader", "prewarm"), "PERF-WEB-002", "Pre-warm WebGL Compatibility shaders during load screen"),
    ("texture-budget", ("vram compression", "texture atlas", "4k texture", "etc2", "astc", "bptc"), "PERF-AST-002", "Enforce compressed VRAM textures and resolution caps"),
    ("net-interest", ("interest management", "spatial", "stateview", "bandwidth", "delta compression"), "PERF-SRV-002", "Filter networked replication spatially per observer"),
    ("alpha-overdraw", ("overdraw", "alpha scissor", "alpha test", "transparent layer"), None, "Prefer alpha scissor/opaque geometry over stacked transparent overdraw"),
    ("lightmap-bake", ("lightmapgi", "baked lighting", "bake light", "lightmap"), None, "Bake static map lighting on mobile/Web presets"),
    ("lod-vis", ("visibility_range", "hlod", "visibleonscreennotifier", "lod", "is_position_in_frustum"), "PERF-GPU-007", "Cull off-screen/distant entities & animations via frustum and LOD"),
)


def _strip_html(raw: str) -> str:
    cleaned = re.sub(r"(?is)<(script|style|nav|header|footer|noscript)[^>]*>.*?</\1>", " ", raw)
    cleaned = re.sub(r"<[^>]+>", " ", cleaned)
    return re.sub(r"\s+", " ", html.unescape(cleaned)).strip()


def _http_get(url: str, timeout: int = 15) -> str:
    req = urllib.request.Request(
        url,
        headers={"User-Agent": "WarBasePerfLoop/2.0 (+https://github.com/thevaidik/warbase-battle-royal)"},
    )
    with urllib.request.urlopen(req, timeout=timeout) as resp:
        return resp.read().decode("utf-8", errors="replace")


def _extract_reddit_text(payload: Any) -> str:
    chunks: list[str] = []

    def walk(node: Any) -> None:
        if isinstance(node, list):
            for item in node:
                walk(item)
        elif isinstance(node, dict):
            data = node.get("data")
            if isinstance(data, dict):
                for field in ("title", "selftext", "body"):
                    val = data.get(field)
                    if isinstance(val, str) and val.strip():
                        chunks.append(val.strip())
                if isinstance(data.get("replies"), dict):
                    walk(data["replies"])
                if isinstance(data.get("children"), list):
                    walk(data["children"])
            else:
                for value in node.values():
                    walk(value)

    walk(payload)
    return "\n".join(chunks)


def _extract_discourse_text(payload: Any) -> str:
    chunks: list[str] = []
    if isinstance(payload, dict):
        if isinstance(payload.get("title"), str):
            chunks.append(payload["title"])
        posts = payload.get("post_stream", {}).get("posts", [])
        if isinstance(posts, list):
            for post in posts:
                if isinstance(post, dict) and isinstance(post.get("cooked"), str):
                    chunks.append(_strip_html(post["cooked"]))
    return "\n".join(chunks)


def _extract_hn_text(item_id: str, timeout: int = 15) -> str:
    root_item = json.loads(_http_get(f"https://hacker-news.firebaseio.com/v0/item/{item_id}.json", timeout=timeout))
    chunks: list[str] = []
    if isinstance(root_item, dict):
        for field in ("title", "text"):
            if isinstance(root_item.get(field), str):
                chunks.append(_strip_html(root_item[field]))
        for kid_id in (root_item.get("kids") or [])[:25]:
            kid = json.loads(_http_get(f"https://hacker-news.firebaseio.com/v0/item/{kid_id}.json", timeout=timeout))
            if isinstance(kid, dict) and isinstance(kid.get("text"), str):
                chunks.append(_strip_html(kid["text"]))
    return "\n".join(chunks)


def fetch_url_text(url: str, timeout: int = 15) -> str:
    """Fetch forum/discussion content from Reddit, Discourse, HN, GitHub, or generic HTML."""
    target = url.strip()
    parsed = urllib.parse.urlparse(target)
    host = parsed.netloc.lower()

    if "news.ycombinator.com" in host:
        qs = urllib.parse.parse_qs(parsed.query)
        item_id = (qs.get("id") or [""])[0]
        if item_id.isdigit():
            return _extract_hn_text(item_id, timeout=timeout)

    if "github.com" in host:
        match = re.match(r"^/([^/]+/[^/]+)/issues/(\d+)", parsed.path)
        if match:
            repo, num = match.group(1), match.group(2)
            issue = json.loads(_http_get(f"https://api.github.com/repos/{repo}/issues/{num}", timeout=timeout))
            comments = json.loads(_http_get(f"https://api.github.com/repos/{repo}/issues/{num}/comments", timeout=timeout))
            parts = [str(issue.get("title", "")), str(issue.get("body", ""))]
            parts.extend(str(c.get("body", "")) for c in comments if isinstance(c, dict))
            return "\n".join(p for p in parts if p.strip())

    candidates = [target]
    if "reddit.com" in host and not target.rstrip("/").endswith((".json", ".rss")):
        base = target.rstrip("/")
        candidates = [base + "/.json?limit=60", base + ".rss"]
    elif "/t/" in parsed.path and not parsed.path.endswith(".json"):
        candidates = [target.rstrip("/") + ".json", target]

    last_err: Exception | None = None
    for candidate in candidates:
        try:
            raw = _http_get(candidate, timeout=timeout)
            if candidate.endswith(".json") or ".json?" in candidate:
                data = json.loads(raw)
                if "reddit.com" in host:
                    return _extract_reddit_text(data)
                if isinstance(data, dict) and "post_stream" in data:
                    return _extract_discourse_text(data)
                return json.dumps(data)
            return _strip_html(raw)
        except Exception as exc:
            last_err = exc
    assert last_err is not None
    raise RuntimeError(f"Failed to fetch {url}: {last_err}") from last_err


def analyze_feedback(text: str, kb: dict) -> dict[str, Any]:
    lowered = text.lower()
    known_ids = {r["id"] for r in kb.get("rules", [])}
    matched_rules: list[str] = []
    gaps: list[dict[str, str]] = []
    seen_topics: set[str] = set()

    for topic_id, keywords, rule_id, summary in TOPIC_EXTRACTORS:
        hits = [kw for kw in keywords if kw in lowered]
        if not hits:
            continue
        seen_topics.add(topic_id)
        if rule_id and rule_id in known_ids:
            if rule_id not in matched_rules:
                matched_rules.append(rule_id)
        else:
            gaps.append({
                "topic": topic_id,
                "matched_keywords": ", ".join(hits),
                "suggested_rule": summary,
            })

    return {
        "topics_detected": sorted(seen_topics),
        "covered_by_existing_rules": matched_rules,
        "unautomated_gaps": gaps,
    }


def record_feedback(
    kb_path: pathlib.Path,
    *,
    source: str,
    summary: str,
    mapped_rules: list[str],
    gaps: list[dict[str, str]],
) -> dict:
    kb = json.loads(kb_path.read_text(encoding="utf-8"))
    history = kb.setdefault("feedback_history", [])
    today = datetime.date.today().isoformat()
    entry = {
        "date": today,
        "source": source,
        "summary": summary.strip(),
        "mapped_rules": mapped_rules,
    }
    if gaps:
        entry["open_gaps"] = [g["topic"] for g in gaps]
    history.append(entry)
    kb["updated_at"] = today
    kb_path.write_text(json.dumps(kb, indent=2) + "\n", encoding="utf-8")
    return entry


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Analyze online/player optimization feedback into perf KB.")
    parser.add_argument("--url", help="Online forum/article URL (Reddit, Discourse/Godot Forum, HN, GitHub, HTML)")
    parser.add_argument("--file", help="Local text/markdown file of feedback")
    parser.add_argument("--text", help="Inline feedback text")
    parser.add_argument("--source", default="manual-feedback", help="Attribution label for recorded feedback")
    parser.add_argument("--summary", help="Short summary when recording to perf_kb.json")
    parser.add_argument("--record", action="store_true", help="Append analysis to scripts/perf_kb.json")
    parser.add_argument("--kb", default=str(KB_PATH), help="Path to perf_kb.json")
    args = parser.parse_args(argv)

    parts: list[str] = []
    source_label = args.source
    if args.url:
        parts.append(fetch_url_text(args.url))
        if source_label == "manual-feedback":
            source_label = args.url
    if args.file:
        parts.append(pathlib.Path(args.file).read_text(encoding="utf-8", errors="replace"))
        if source_label == "manual-feedback":
            source_label = args.file
    if args.text:
        parts.append(args.text)

    combined = "\n".join(parts).strip()
    if not combined:
        parser.error("Provide --url, --file, or --text")

    kb_path = pathlib.Path(args.kb)
    kb = json.loads(kb_path.read_text(encoding="utf-8"))
    result = analyze_feedback(combined, kb)

    if args.record:
        summary_text = args.summary or (combined[:180].replace("\n", " ").strip())
        entry = record_feedback(
            kb_path,
            source=source_label,
            summary=summary_text,
            mapped_rules=result["covered_by_existing_rules"],
            gaps=result["unautomated_gaps"],
        )
        result["recorded_entry"] = entry

    print(json.dumps(result, indent=2))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
