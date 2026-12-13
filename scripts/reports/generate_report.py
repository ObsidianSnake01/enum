#!/usr/bin/env python3
"""Create a local Markdown and HTML summary from an Enum JSON report."""
from __future__ import annotations

import argparse
import html
import json
import urllib.error
import urllib.request
from pathlib import Path


def counts(data: dict) -> dict[str, int]:
    candidates = {
        "Pages": ("pages",), "Forms": ("forms",), "Script assets": ("scriptAssets",),
        "API paths": ("apiPaths",), "Applications": ("applications",),
        "Listening TCP ports": ("listeningTcpPorts", "listeners"),
        "Open TCP ports": ("openTcpPorts",), "Services": ("services",),
        "Disks": ("disks",), "Network adapters": ("adapters",),
    }
    result = {}
    for label, keys in candidates.items():
        for key in keys:
            value = data.get(key)
            if isinstance(value, (list, dict)) and value:
                result[label] = len(value)
                break
    return result


def inventory_facts(data: dict) -> list[str]:
    facts = [f"Report type: {data.get('reportType', 'inventory')}", f"Mode: {data.get('mode', 'not recorded')}"]
    target = data.get("target") or data.get("computerName") or data.get("hostname")
    if target:
        facts.append(f"Target: {target}")
    if data.get("generatedAt"):
        facts.append(f"Collected: {data['generatedAt']}")
    for key in ("operatingSystem", "os", "platform"):
        value = data.get(key)
        if isinstance(value, dict):
            value = value.get("caption") or value.get("name") or value.get("Caption")
        if isinstance(value, str) and value:
            facts.append(f"Operating system: {value}")
            break
    if isinstance(data.get("rootResponse"), dict):
        response = data["rootResponse"]
        facts.append(f"HTTP status: {response.get('status', 'not recorded')}")
        facts.append(f"DNS addresses found: {len(data.get('dnsAddresses', []))}")
        if data.get("requestsMade") is not None:
            facts.append(f"Website requests made: {data['requestsMade']}")
    if data.get("comparison"):
        comp = data["comparison"]
        facts.append(f"Changed fields since prior report: {comp.get('changedFields', 0)}")
    return facts


def ollama_summary(data: dict, model: str, timeout: int) -> str:
    # Ollama is intentionally restricted to this computer; report data is never sent elsewhere.
    payload = json.dumps({"model": model, "stream": False, "format": "", "prompt": (
        "Write a concise but detailed technical summary in plain language. Use only facts in the input. "
        "Do not infer vulnerabilities or invent meaning. Mention noteworthy counts, gaps, and changes. "
        "Do not repeat IP addresses, account names, or other identifying values. Keep it under 350 words.\n\n"
        + json.dumps({"facts": inventory_facts(data), "counts": counts(data)}, ensure_ascii=False)
    )}).encode()
    request = urllib.request.Request("http://127.0.0.1:11434/api/generate", data=payload,
                                     headers={"Content-Type": "application/json"}, method="POST")
    try:
        with urllib.request.urlopen(request, timeout=timeout) as response:
            result = json.loads(response.read(1_000_000))
        text = result.get("response", "").strip()
        if not text:
            raise ValueError("Ollama returned an empty summary")
        return text
    except (urllib.error.URLError, TimeoutError, OSError, ValueError, json.JSONDecodeError) as error:
        raise RuntimeError(f"Could not create the optional local model summary: {error}") from error


def svg_chart(values: dict[str, int]) -> str:
    if not values:
        return "<p>No countable inventory data was found for a chart.</p>"
    width, bar_h, gap, left = 620, 24, 14, 190
    max_value = max(values.values()) or 1
    rows = []
    for index, (label, value) in enumerate(values.items()):
        y = index * (bar_h + gap) + 8
        bar_width = round((width - left - 52) * value / max_value)
        rows.append(f'<text x="0" y="{y + 17}">{html.escape(label)}</text>'
                    f'<rect x="{left}" y="{y}" width="{bar_width}" height="{bar_h}" rx="4" fill="#367bf5"/>'
                    f'<text x="{left + bar_width + 8}" y="{y + 17}">{value}</text>')
    height = len(rows) * (bar_h + gap) + 8
    return f'<svg role="img" aria-label="Inventory counts" viewBox="0 0 {width} {height}" xmlns="http://www.w3.org/2000/svg">' + "".join(rows) + "</svg>"


def main() -> int:
    parser = argparse.ArgumentParser(description="Create a local technical summary from an Enum JSON report.")
    parser.add_argument("input", type=Path, help="Enum JSON report")
    parser.add_argument("--output", type=Path, default=Path("enum-report"), help="Output basename or directory")
    parser.add_argument("--ollama-model", help="Use this model through local Ollama at 127.0.0.1:11434")
    parser.add_argument("--timeout", type=int, default=90)
    args = parser.parse_args()
    if not 1 <= args.timeout <= 300:
        parser.error("--timeout must be between 1 and 300 seconds")
    data = json.loads(args.input.read_text(encoding="utf-8"))
    if not isinstance(data, dict):
        parser.error("input must contain a JSON object")
    output = args.output
    if output.exists() and output.is_dir() or str(output).endswith(("/", "\\")):
        output.mkdir(parents=True, exist_ok=True)
        base = output / "enum-report"
    else:
        output.parent.mkdir(parents=True, exist_ok=True)
        base = output
    facts = inventory_facts(data)
    summary = ollama_summary(data, args.ollama_model, args.timeout) if args.ollama_model else (
        "This report summarizes a read-only Enum inventory. It records the collection scope and available counts; "
        "the chart below provides a quick view of the inventory sections that contain data."
    )
    markdown = "# Technical Summary\n\n" + summary + "\n\n## Inventory details\n\n" + "\n".join(f"- {fact}" for fact in facts)
    if counts(data):
        markdown += "\n\n## Counts\n\n" + "\n".join(f"- {name}: {value}" for name, value in counts(data).items())
    md_path, html_path = base.with_suffix(".md"), base.with_suffix(".html")
    md_path.write_text(markdown + "\n", encoding="utf-8")
    chart = svg_chart(counts(data))
    page = ("<!doctype html><html lang=\"en\"><meta charset=\"utf-8\"><meta name=\"viewport\" content=\"width=device-width\">"
            "<title>Enum Technical Summary</title><style>body{font:16px system-ui;max-width:900px;margin:3rem auto;padding:0 1rem;color:#182230}"
            "section{margin:2rem 0}svg{width:100%;max-width:700px}text{font:14px system-ui;fill:#182230}rect{fill:#367bf5}</style><body>"
            f"<h1>Technical Summary</h1><section><p>{html.escape(summary)}</p></section><section><h2>Inventory details</h2><ul>"
            + "".join(f"<li>{html.escape(fact)}</li>" for fact in facts)
            + f"</ul></section><section><h2>Inventory counts</h2>{chart}</section></body></html>")
    html_path.write_text(page, encoding="utf-8")
    print(f"Created local report: {md_path} and {html_path}")
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except (OSError, json.JSONDecodeError, RuntimeError) as error:
        raise SystemExit(f"error: {error}")
