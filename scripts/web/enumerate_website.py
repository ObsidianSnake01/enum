#!/usr/bin/env python3
"""Bounded, same-origin website inventory. It never submits forms."""
from __future__ import annotations

import argparse
import csv
import html
import json
import re
import socket
import ssl
import sys
import time
from collections import deque
from datetime import datetime, timezone
from html.parser import HTMLParser
from pathlib import Path
from urllib.error import HTTPError, URLError
from urllib.parse import urldefrag, urljoin, urlsplit, urlunsplit
from urllib.request import Request, urlopen


MAX_BODY = 1_048_576
API_RE = re.compile(r"/(?:api/|graphql(?:/|\b)|v\d+/)[^\s<>\"']+", re.I)
SECURITY_HEADERS = (
    "server", "content-security-policy", "strict-transport-security",
    "x-content-type-options", "x-frame-options", "referrer-policy",
    "permissions-policy", "cache-control", "x-robots-tag",
)


def clean_url(url: str) -> str:
    parts = urlsplit(url)
    return urlunsplit((parts.scheme, parts.netloc, parts.path or "/", "", ""))


def same_origin(left: str, right: str) -> bool:
    a, b = urlsplit(left), urlsplit(right)
    def origin(parts):
        scheme = parts.scheme.lower()
        return scheme, (parts.hostname or "").lower(), parts.port or (80 if scheme == "http" else 443)
    return origin(a) == origin(b)


def summarize_cookies(values: list[str]) -> list[dict]:
    result = []
    for value in values:
        parts = [part.strip() for part in value.split(";")]
        name = parts[0].split("=", 1)[0].strip() if parts else ""
        attrs = {}
        for part in parts[1:]:
            key, separator, item = part.partition("=")
            attrs[key.strip().lower()] = item.strip() if separator else True
        result.append({
            "name": name,
            "secure": "secure" in attrs,
            "httpOnly": "httponly" in attrs,
            "sameSite": attrs.get("samesite", ""),
            "partitioned": "partitioned" in attrs,
        })
    return result


class PageParser(HTMLParser):
    def __init__(self) -> None:
        super().__init__(convert_charrefs=True)
        self.links: list[str] = []
        self.scripts: list[str] = []
        self.forms: list[dict[str, str]] = []
        self.title = ""
        self.in_title = False

    def handle_starttag(self, tag: str, attrs: list[tuple[str, str | None]]) -> None:
        data = {key.lower(): value or "" for key, value in attrs}
        if tag.lower() == "a" and data.get("href"):
            self.links.append(data["href"])
        elif tag.lower() == "script" and data.get("src"):
            self.scripts.append(data["src"])
        elif tag.lower() == "form":
            self.forms.append({key: data.get(key, "") for key in ("id", "name", "action", "enctype")} | {"method": (data.get("method") or "get").lower()})
        elif tag.lower() == "title":
            self.in_title = True

    def handle_endtag(self, tag: str) -> None:
        if tag.lower() == "title":
            self.in_title = False

    def handle_data(self, data: str) -> None:
        if self.in_title:
            self.title += data


class Scanner:
    def __init__(self, url: str, timeout: int, max_pages: int, max_requests: int) -> None:
        self.url = url
        self.timeout = timeout
        self.max_pages = max_pages
        self.max_requests = max_requests
        self.requests = 0

    def get(self, url: str, limit: int = 0) -> dict | None:
        if self.requests >= self.max_requests:
            return None
        self.requests += 1
        request = Request(url, headers={"User-Agent": "enum-inventory/1.0", "Accept": "text/html,*/*;q=0.5"})
        try:
            response = urlopen(request, timeout=self.timeout)
        except HTTPError as error:
            response = error
        except (URLError, TimeoutError, OSError) as error:
            return {"status": 0, "error": str(error), "url": clean_url(url), "headers": {}, "body": "", "contentType": ""}
        with response:
            body = response.read(limit or 0) if limit else b""
            headers = {name: response.headers.get(name) for name in SECURITY_HEADERS if response.headers.get(name)}
            cookies = summarize_cookies(response.headers.get_all("Set-Cookie", []))
            return {
                "status": int(response.status),
                "reason": getattr(response, "reason", ""),
                "url": clean_url(response.geturl()),
                "contentType": response.headers.get_content_type(),
                "headers": headers,
                "cookies": cookies,
                "body": body.decode(response.headers.get_content_charset() or "utf-8", "replace"),
            }

    def run(self, mode: str, check_paths: bool = True) -> dict:
        parts = urlsplit(self.url)
        try:
            dns = sorted({item[4][0] for item in socket.getaddrinfo(parts.hostname, parts.port or (443 if parts.scheme == "https" else 80), type=socket.SOCK_STREAM)})
        except OSError:
            dns = []
        root = self.get(self.url, MAX_BODY if mode != "quick" else 0)
        report = {
            "schemaVersion": 1,
            "reportType": "website-inventory",
            "generatedAt": datetime.now(timezone.utc).isoformat(),
            "target": clean_url(self.url),
            "mode": mode,
            "requestLimit": self.max_requests,
            "dnsAddresses": dns,
            "rootResponse": {key: value for key, value in (root or {}).items() if key != "body"},
            "tlsCertificate": self.tls(parts.hostname, parts.port or 443) if parts.scheme == "https" else None,
            "metadata": [],
            "pages": [],
            "scriptAssets": [],
            "forms": [],
            "apiPaths": [],
            "openTcpPorts": [],
        }
        if check_paths:
            for path in ("/robots.txt", "/sitemap.xml", "/.well-known/security.txt"):
                base = urlsplit(self.url)
                metadata_url = urlunsplit((base.scheme, base.netloc, path, "", ""))
                result = self.get(metadata_url, 16_384)
                if result:
                    report["metadata"].append({key: value for key, value in result.items() if key != "url"})
        if mode in ("full", "active") and root and root.get("body"):
            queue: deque[str] = deque([clean_url(root["url"])])
            visited = {clean_url(root["url"])}
            pages = []
            assets_to_read: deque[str] = deque()
            while queue and len(pages) < self.max_pages and self.requests < self.max_requests:
                page_url = queue.popleft()
                page = root if page_url == clean_url(root["url"]) else self.get(page_url, MAX_BODY)
                if not page or "html" not in page.get("contentType", ""):
                    continue
                parser = PageParser()
                parser.feed(page.get("body", ""))
                final_url = clean_url(page.get("url", page_url))
                pages.append({
                    "url": final_url, "status": page.get("status"), "title": parser.title.strip(),
                    "linkCount": 0, "formCount": len(parser.forms),
                    "contentType": page.get("contentType", ""),
                    "headers": page.get("headers", {}), "cookies": page.get("cookies", []),
                })
                for raw in parser.links:
                    candidate = urldefrag(urljoin(final_url, html.unescape(raw)))[0]
                    if "?" in candidate or not same_origin(self.url, candidate):
                        continue
                    candidate = clean_url(candidate)
                    if candidate not in visited and len(visited) < self.max_pages:
                        visited.add(candidate)
                        queue.append(candidate)
                        pages[-1]["linkCount"] += 1
                for raw in parser.scripts:
                    candidate = clean_url(urljoin(final_url, html.unescape(raw)))
                    if candidate not in report["scriptAssets"]:
                        report["scriptAssets"].append(candidate)
                    if same_origin(self.url, candidate) and candidate not in assets_to_read:
                        assets_to_read.append(candidate)
                for form in parser.forms:
                    # Field values and bodies are never collected or submitted.
                    action = urlsplit(urljoin(final_url, form.get("action") or final_url))
                    safe_action = urlunsplit((action.scheme, action.netloc, action.path or "/", "", ""))
                    report["forms"].append({"page": final_url, **form, "action": safe_action})
                report["apiPaths"].extend(API_RE.findall(page.get("body", "")))
                time.sleep(0.1)
            for asset in list(assets_to_read)[: min(10, self.max_requests - self.requests)]:
                result = self.get(asset, 262_144)
                if result:
                    report["apiPaths"].extend(API_RE.findall(result.get("body", "")))
                    time.sleep(0.1)
            report["pages"] = pages
            report["apiPaths"] = sorted(set(path.rstrip(")]};,.") for path in report["apiPaths"]))
        if mode == "active":
            ports = sorted({parts.port or (443 if parts.scheme == "https" else 80), 80, 443, 8080, 8443})
            for port in ports:
                try:
                    with socket.create_connection((parts.hostname, port), timeout=min(self.timeout, 2)):
                        report["openTcpPorts"].append(port)
                except OSError:
                    pass
        report["requestsMade"] = self.requests
        return report

    def tls(self, host: str | None, port: int) -> dict | None:
        if not host:
            return None
        try:
            context = ssl.create_default_context()
            with socket.create_connection((host, port), timeout=self.timeout) as sock:
                with context.wrap_socket(sock, server_hostname=host) as secure:
                    cert = secure.getpeercert()
            subject = ", ".join("=".join(item) for group in cert.get("subject", ()) for item in group)
            issuer = ", ".join("=".join(item) for group in cert.get("issuer", ()) for item in group)
            return {"subject": subject, "issuer": issuer, "validFrom": cert.get("notBefore"), "validTo": cert.get("notAfter")}
        except (OSError, ssl.SSLError) as error:
            return {"error": str(error)}


def flatten(value, prefix="") -> dict[str, str]:
    if isinstance(value, dict):
        result = {}
        for key, item in value.items():
            result.update(flatten(item, f"{prefix}.{key}" if prefix else str(key)))
        return result
    if isinstance(value, list):
        result = {}
        for index, item in enumerate(value):
            result.update(flatten(item, f"{prefix}[{index}]"))
        return result
    return {prefix: "" if value is None else str(value)}


def compare_report(current: dict, previous_path: Path) -> dict:
    previous = json.loads(previous_path.read_text(encoding="utf-8"))
    before, after = flatten(previous), flatten(current)
    changes = []
    for key in sorted(set(before) | set(after)):
        if key == "generatedAt":
            continue
        if before.get(key) != after.get(key):
            changes.append({"path": key, "previous": before.get(key), "current": after.get(key)})
    current["comparison"] = {"previousReport": str(previous_path), "changedFields": len(changes), "changes": changes}
    return current


def write_report(report: dict, path: Path) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    if path.suffix.lower() == ".json":
        path.write_text(json.dumps(report, indent=2, ensure_ascii=False), encoding="utf-8")
    elif path.suffix.lower() == ".csv":
        flat = flatten(report)
        with path.open("w", newline="", encoding="utf-8") as stream:
            writer = csv.writer(stream)
            writer.writerow(("Path", "Value"))
            writer.writerows((key, flat[key]) for key in sorted(flat))
    else:
        raise ValueError("Report path must end in .json or .csv.")


def main() -> int:
    parser = argparse.ArgumentParser(description="Collect bounded, read-only website inventory.")
    parser.add_argument("url")
    parser.add_argument("--mode", choices=("quick", "full", "active"), default="quick")
    parser.add_argument("--timeout", type=int, default=10)
    parser.add_argument("--max-pages", type=int, default=20)
    parser.add_argument("--max-requests", type=int, default=40)
    parser.add_argument("--no-path-checks", action="store_true")
    parser.add_argument("--report-path", type=Path)
    parser.add_argument("--compare-to", type=Path)
    args = parser.parse_args()
    parts = urlsplit(args.url)
    if parts.scheme not in ("http", "https") or not parts.hostname or parts.username or parts.password:
        parser.error("URL must be http(s) and must not include embedded credentials")
    if not 1 <= args.timeout <= 60 or not 1 <= args.max_pages <= 100 or not 1 <= args.max_requests <= 200:
        parser.error("timeout, page count, or request limit is outside the allowed range")
    if args.compare_to and not args.report_path:
        parser.error("--compare-to requires --report-path")
    scanner = Scanner(args.url, args.timeout, args.max_pages, args.max_requests)
    report = scanner.run(args.mode, not args.no_path_checks)
    if args.compare_to:
        report = compare_report(report, args.compare_to)
    root = report.get("rootResponse") or {}
    print(f"Website inventory: {report['target']} | mode: {args.mode} | HTTP: {root.get('status', 0)} | requests: {report['requestsMade']}")
    if args.mode in ("full", "active"):
        print(f"Pages: {len(report['pages'])}; forms: {len(report['forms'])}; script assets: {len(report['scriptAssets'])}; API paths: {len(report['apiPaths'])}")
    if args.mode == "active":
        print("Open TCP ports: " + ", ".join(map(str, report["openTcpPorts"])))
    if report.get("comparison"):
        print(f"Changed report fields: {report['comparison']['changedFields']}")
    if args.report_path:
        write_report(report, args.report_path)
        print(f"Report saved: {args.report_path.resolve()}")
    print("Website inventory complete. Forms are inspected but never submitted.")
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except (OSError, ValueError) as error:
        print(f"error: {error}", file=sys.stderr)
        raise SystemExit(1)
