#!/usr/bin/env python3
"""
c3_ls Performance, Latency & Reliability Benchmarking Harness.

Profiles end-to-end response distributions, throughput, memory stability (RSS),
and SLA compliance across all implemented server capabilities.
"""

from __future__ import annotations

import argparse
import json
import os
import queue
import re
import subprocess
import sys
import threading
import time
from dataclasses import dataclass
from pathlib import Path
from typing import Any, Callable

DEFAULT_SERVER_BIN = os.path.join(os.path.dirname(__file__), "build", "c3_ls")
DEFAULT_PROJECT_ROOT = os.path.abspath(os.path.dirname(__file__))



# ============================================================================
# Protocol & Server Session
# ============================================================================

def encode_lsp(obj: dict[str, Any]) -> bytes:
    body = json.dumps(obj, separators=(",", ":")).encode("utf-8")
    return f"Content-Length: {len(body)}\r\n\r\n".encode("ascii") + body


class LspSession:
    """Manages an active LSP server process, requests, and incoming notifications."""

    def __init__(self, binary_path: str, workspace_root: str):
        if not os.path.isfile(binary_path):
            raise FileNotFoundError(f"LSP server binary not found at '{binary_path}'. Run 'c3c build' first.")

        self.proc = subprocess.Popen(
            [binary_path, "--log-level", "error"],
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
        )
        self.response_queue: queue.Queue[dict[str, Any]] = queue.Queue()
        self.notification_queue: queue.Queue[dict[str, Any]] = queue.Queue()
        self.msg_id = 0
        self.running = True

        self.reader_thread = threading.Thread(target=self._reader_loop, daemon=True)
        self.reader_thread.start()

        root_uri = Path(workspace_root).as_uri()
        self.request("initialize", {
            "processId": os.getpid(),
            "rootUri": root_uri,
            "capabilities": {},
        })
        self.notify("initialized", {})

    def _reader_loop(self):
        stdout = self.proc.stdout
        while self.running:
            header = b""
            while not header.endswith(b"\r\n\r\n"):
                ch = stdout.read(1)
                if not ch:
                    self.running = False
                    return
                header += ch

            content_length = None
            for line in header.split(b"\r\n"):
                if line.lower().startswith(b"content-length:"):
                    content_length = int(line.split(b":")[1].strip())

            if content_length is None:
                continue

            body = stdout.read(content_length)
            if not body:
                self.running = False
                return

            try:
                msg = json.loads(body.decode("utf-8"))
                msg["_bytes"] = content_length
                if "id" in msg and msg["id"] is not None:
                    self.response_queue.put(msg)
                elif "method" in msg:
                    self.notification_queue.put(msg)
            except Exception:
                pass

    def notify(self, method: str, params: dict[str, Any]):
        payload = {"jsonrpc": "2.0", "method": method, "params": params}
        try:
            self.proc.stdin.write(encode_lsp(payload))
            self.proc.stdin.flush()
        except Exception:
            pass

    def request(self, method: str, params: dict[str, Any], timeout: float = 10.0) -> tuple[dict[str, Any] | None, float, bool]:
        """Returns: (response_payload, latency_ms, success)"""
        self.msg_id += 1
        req_id = self.msg_id
        payload = {
            "jsonrpc": "2.0",
            "id": req_id,
            "method": method,
            "params": params,
        }

        t0 = time.perf_counter_ns()
        try:
            self.proc.stdin.write(encode_lsp(payload))
            self.proc.stdin.flush()
        except Exception:
            return None, 0.0, False

        deadline = time.time() + timeout
        while time.time() < deadline:
            try:
                msg = self.response_queue.get(timeout=0.05)
                if msg.get("id") == req_id:
                    lat_ms = (time.perf_counter_ns() - t0) / 1_000_000.0
                    return msg, lat_ms, True
                self.response_queue.put(msg)
            except queue.Empty:
                pass

        lat_ms = (time.perf_counter_ns() - t0) / 1_000_000.0
        return None, lat_ms, False

    def wait_for_notification(self, method: str, target_uri: str | None = None, timeout: float = 5.0) -> tuple[dict[str, Any] | None, float, bool]:
        """Awaits an asynchronous server notification (e.g. textDocument/publishDiagnostics)."""
        t0 = time.perf_counter_ns()
        deadline = time.time() + timeout
        while time.time() < deadline:
            try:
                msg = self.notification_queue.get(timeout=0.05)
                if msg.get("method") == method:
                    if target_uri is None or msg.get("params", {}).get("uri") == target_uri:
                        lat_ms = (time.perf_counter_ns() - t0) / 1_000_000.0
                        return msg, lat_ms, True
                self.notification_queue.put(msg)
            except queue.Empty:
                pass
        lat_ms = (time.perf_counter_ns() - t0) / 1_000_000.0
        return None, lat_ms, False

    def open_document(self, uri: str, content: str, language_id: str = "c3", version: int = 1):
        self.notify("textDocument/didOpen", {
            "textDocument": {
                "uri": uri,
                "languageId": language_id,
                "version": version,
                "text": content,
            }
        })

    def change_document(self, uri: str, content: str, version: int = 2):
        self.notify("textDocument/didChange", {
            "textDocument": {"uri": uri, "version": version},
            "contentChanges": [{"text": content}],
        })

    def change_document_range(
        self,
        uri: str,
        start_line: int,
        start_char: int,
        end_line: int,
        end_char: int,
        text: str,
        version: int,
    ):
        self.notify("textDocument/didChange", {
            "textDocument": {"uri": uri, "version": version},
            "contentChanges": [{
                "range": {
                    "start": {"line": start_line, "character": start_char},
                    "end": {"line": end_line, "character": end_char},
                },
                "text": text,
            }],
        })

    def save_document(self, uri: str):
        self.notify("textDocument/didSave", {
            "textDocument": {"uri": uri}
        })

    def close_document(self, uri: str):
        self.notify("textDocument/didClose", {
            "textDocument": {"uri": uri}
        })

    def get_rss_kb(self) -> int:
        pid = self.proc.pid
        try:
            with open(f"/proc/{pid}/status") as f:
                for line in f:
                    if line.startswith("VmRSS:"):
                        return int(line.split()[1])
        except Exception:
            pass

        try:
            out = subprocess.check_output(["ps", "-o", "rss=", "-p", str(pid)])
            return int(out.strip())
        except Exception:
            pass

        return 0

    def close(self):
        try:
            self.request("shutdown", {}, timeout=1.0)
            self.notify("exit", {})
            self.proc.wait(timeout=1.0)
        except Exception:
            self.proc.kill()


# ============================================================================
# Telemetry & Workload Definition
# ============================================================================

@dataclass
class SourceTarget:
    path: str
    rel_path: str
    uri: str
    content: str
    line_count: int
    char_count: int
    ident_pos: tuple[int, int]
    call_pos: tuple[int, int]
    member_pos: tuple[int, int]


@dataclass
class EndpointDef:
    name: str
    method: str
    make_params: Callable[[SourceTarget], dict[str, Any]]


EXPR_MEMBER = re.compile(r"[\)\]]\.([A-Za-z_])")


def expr_member_positions(content: str) -> list[tuple[int, int]]:
    """Members accessed on a call, index or parenthesized expression, as in `(a - b).x` or `v[i].x`."""
    return [
        (idx, m.start(1))
        for idx, line in enumerate(content.splitlines())
        if not line.strip().startswith(("//", "*", "<*"))
        for m in EXPR_MEMBER.finditer(line)
    ]


STRING_OR_CHAR = re.compile(r"\"(?:\\.|[^\"\\])*\"|'(?:\\.|[^'\\])*'")
TYPED_IDENT = re.compile(r"(?<![\w.:@$#])([A-Za-z_]\w{2,})")


def typed_ident_positions(content: str, per_file: int) -> list[tuple[int, int]]:
    """Spots right after the first letter of an identifier used inside code,
    where a user typing it gets the completion list for that letter."""
    found = []
    for idx, line in enumerate(content.splitlines()):
        stripped = line.strip()
        if not line.startswith(("\t", " ")) or not stripped or stripped.startswith(("//", "*", "<*", "/*")):
            continue
        code = STRING_OR_CHAR.sub(lambda m: " " * len(m.group(0)), line.split("//")[0])
        for m in TYPED_IDENT.finditer(code):
            found.append((idx, m.start(1) + 1))
    if len(found) <= per_file:
        return found
    step = len(found) / per_file
    return [found[int(i * step)] for i in range(per_file)]


def scan_source_positions(content: str) -> tuple[tuple[int, int], tuple[int, int], tuple[int, int]]:
    """Scans for valid identifier, call, and member-access positions."""
    lines = content.splitlines()
    ident_pos = (max(0, len(lines) // 2), 4)
    call_pos = (max(0, len(lines) // 2), 10)
    member_pos = (max(0, len(lines) // 2), 4)

    ident_found = False
    call_found = False
    member_found = False

    # For fn/macro the name is the identifier before `(`, not the return type.
    ident_pattern = re.compile(r"\b(?:fn|macro)\b[^(;]*?([A-Za-z_][A-Za-z0-9_]*)\s*\(|\b(?:struct|enum|typedef|alias|var)\s+([A-Za-z_][A-Za-z0-9_]*)")

    for idx, line in enumerate(lines):
        stripped = line.strip()
        if not stripped or stripped.startswith("//") or stripped.startswith("/*") or stripped.startswith("<*"):
            continue

        if not ident_found:
            m = ident_pattern.search(line)
            if m:
                ident_pos = (idx, m.start(m.lastindex) + 1)
                ident_found = True

        if not call_found and "(" in line and ")" in line:
            p_idx = line.find("(")
            if p_idx > 0 and (line[p_idx - 1].isalnum() or line[p_idx - 1] == "_"):
                call_pos = (idx, p_idx + 1)
                call_found = True

        if not member_found and "." in line:
            dot_idx = line.find(".")
            if dot_idx > 0 and dot_idx + 1 < len(line) and line[dot_idx + 1].isalpha():
                member_pos = (idx, dot_idx + 2)
                member_found = True

        if ident_found and call_found and member_found:
            break

    return ident_pos, call_pos, member_pos


def build_endpoints() -> list[EndpointDef]:
    return [
        EndpointDef(
            name="completion",
            method="textDocument/completion",
            make_params=lambda f: {
                "textDocument": {"uri": f.uri},
                "position": {"line": f.member_pos[0], "character": f.member_pos[1]},
            },
        ),
        EndpointDef(
            name="hover",
            method="textDocument/hover",
            make_params=lambda f: {
                "textDocument": {"uri": f.uri},
                "position": {"line": f.ident_pos[0], "character": f.ident_pos[1]},
            },
        ),
        EndpointDef(
            name="definition",
            method="textDocument/definition",
            make_params=lambda f: {
                "textDocument": {"uri": f.uri},
                "position": {"line": f.ident_pos[0], "character": f.ident_pos[1]},
            },
        ),
        EndpointDef(
            name="signatureHelp",
            method="textDocument/signatureHelp",
            make_params=lambda f: {
                "textDocument": {"uri": f.uri},
                "position": {"line": f.call_pos[0], "character": f.call_pos[1]},
            },
        ),
        EndpointDef(
            name="references",
            method="textDocument/references",
            make_params=lambda f: {
                "textDocument": {"uri": f.uri},
                "position": {"line": f.ident_pos[0], "character": f.ident_pos[1]},
                "context": {"includeDeclaration": True},
            },
        ),
        EndpointDef(
            name="prepareRename",
            method="textDocument/prepareRename",
            make_params=lambda f: {
                "textDocument": {"uri": f.uri},
                "position": {"line": f.ident_pos[0], "character": f.ident_pos[1]},
            },
        ),
        EndpointDef(
            name="rename",
            method="textDocument/rename",
            make_params=lambda f: {
                "textDocument": {"uri": f.uri},
                "position": {"line": f.ident_pos[0], "character": f.ident_pos[1]},
                "newName": "bench_symbol_rename",
            },
        ),
        EndpointDef(
            name="codeAction",
            method="textDocument/codeAction",
            make_params=lambda f: {
                "textDocument": {"uri": f.uri},
                "range": {
                    "start": {"line": f.ident_pos[0], "character": 0},
                    "end": {"line": f.ident_pos[0], "character": 10},
                },
                "context": {"diagnostics": []},
            },
        ),
        EndpointDef(
            name="inlayHint",
            method="textDocument/inlayHint",
            make_params=lambda f: {
                "textDocument": {"uri": f.uri},
                "range": {"start": {"line": 0, "character": 0}, "end": {"line": f.line_count, "character": 0}},
            },
        ),
        EndpointDef(
            name="documentSymbol",
            method="textDocument/documentSymbol",
            make_params=lambda f: {
                "textDocument": {"uri": f.uri}
            },
        ),
        EndpointDef(
            name="workspaceSymbol",
            method="workspace/symbol",
            make_params=lambda _: {"query": "parse"},
        ),
        EndpointDef(
            name="semanticTokens",
            method="textDocument/semanticTokens/full",
            make_params=lambda f: {
                "textDocument": {"uri": f.uri}
            },
        ),
        EndpointDef(
            name="foldingRange",
            method="textDocument/foldingRange",
            make_params=lambda f: {
                "textDocument": {"uri": f.uri}
            },
        ),
        EndpointDef(
            name="formatting",
            method="textDocument/formatting",
            make_params=lambda f: {
                "textDocument": {"uri": f.uri},
                "options": {"tabSize": 4, "insertSpaces": False},
            },
        ),
        EndpointDef(
            name="rangeFormatting",
            method="textDocument/rangeFormatting",
            make_params=lambda f: {
                "textDocument": {"uri": f.uri},
                "range": {
                    "start": {"line": max(0, (f.line_count // 2) - 10), "character": 0},
                    "end": {"line": min(f.line_count - 1, (f.line_count // 2) + 10), "character": 0},
                },
                "options": {"tabSize": 4, "insertSpaces": False},
            },
        ),
    ]


def load_project_files(root: str) -> list[SourceTarget]:
    targets = []
    root_path = Path(root)
    try:
        proc = subprocess.run(
            ["git", "ls-files", "*.c3"],
            cwd=root,
            capture_output=True,
            text=True,
            check=True,
        )
        candidates = [root_path / f for f in proc.stdout.splitlines() if f]
    except Exception:
        candidates = list((root_path / "src").rglob("*.c3")) + list((root_path / "test").rglob("*.c3"))

    for p in candidates:
        if "build" in p.parts:
            continue
        try:
            content = p.read_text(encoding="utf-8", errors="ignore")
            lines = content.splitlines()
            if lines:
                ident_pos, call_pos, member_pos = scan_source_positions(content)
                targets.append(SourceTarget(
                    path=str(p),
                    rel_path=str(p.relative_to(root)),
                    uri=p.as_uri(),
                    content=content,
                    line_count=len(lines),
                    char_count=len(content),
                    ident_pos=ident_pos,
                    call_pos=call_pos,
                    member_pos=member_pos,
                ))
        except Exception:
            pass
    return targets


def load_stdlib_sources() -> list[tuple[str, str]]:
    """The stdlib files c3c reports, by resolved path as the server loads them."""
    try:
        env = subprocess.run(["c3c", "compile", "--build-env"], capture_output=True, text=True, check=True).stdout
    except Exception:
        print("c3c not found; skipping stdlib expression hovers")
        return []
    m = re.search(r"^Stdlib\s*:\s*(.*)$", env, re.M)
    if not m:
        return []
    root = Path(m.group(1).strip()).resolve()
    return [(p.as_uri(), p.read_text(encoding="utf-8", errors="ignore")) for p in sorted(root.rglob("*.c3"))]


def compute_distribution(samples: list[float]) -> dict[str, float]:
    if not samples:
        return {"min": 0, "mean": 0, "p50": 0, "p90": 0, "p95": 0, "p99": 0, "max": 0, "count": 0}
    s = sorted(samples)
    n = len(s)

    def pct(q: float) -> float:
        return s[min(int(n * q), n - 1)]

    return {
        "count": n,
        "min": s[0],
        "mean": sum(s) / n,
        "p50": pct(0.50),
        "p90": pct(0.90),
        "p95": pct(0.95),
        "p99": pct(0.99),
        "max": s[-1],
    }


DEFAULT_BURST_SNIPPET = (
    "\nfn int _bench_tmp(int a, int b) {\n"
    "\tint sum = a + b;\n"
    "\tfor (int i = 0; i < 4; i++) sum += i;\n"
    "\treturn sum;\n"
    "}\n"
)

EVERYTHING_MID_SNIPPET = (
    "\n\tVector2D v_bench = { 1.0f, 2.0f };\n"
    "\tVector2D v_sum = v_bench + (Vector2D){ 3.0f, 4.0f };\n"
    "\tfloat dist = v_sum.x + plyr.base.x + rec.id;\n"
    "\tGenericStack{int} bench_stack;\n"
    "\tbench_stack.push((int)dist);\n"
    "\t(void)bench_stack;\n"
)


def find_insert_pos(content: str, marker: str | None = None) -> tuple[int, int]:
    lines = content.split("\n")
    if marker:
        for idx, line in enumerate(lines):
            if marker in line:
                return idx, len(line)
    # Prefer a blank line near the middle of the file
    mid = len(lines) // 2
    for offset in range(len(lines)):
        for cand in (mid + offset, mid - offset):
            if 0 <= cand < len(lines) and lines[cand].strip() == "":
                return cand, len(lines[cand])
    return len(lines) - 1, len(lines[-1])


def run_typing_and_backspace_burst(
    session: LspSession,
    uri: str,
    base_content: str,
    version: int,
    snippet: str = DEFAULT_BURST_SNIPPET,
    marker: str | None = None,
    timeout: float = 3.0,
) -> tuple[int, float, bool, float, bool]:
    """
    Simulates rapid incremental multi-line typing followed by a rapid backspace burst.
    Returns: (next_version, type_lat_ms, type_ok, backspace_lat_ms, backspace_ok)
    """
    cur_line, cur_char = find_insert_pos(base_content, marker=marker)
    edits: list[tuple[int, int, int, int]] = []

    # 1. Rapid typing burst (char-by-char incremental inserts)
    t0 = time.perf_counter_ns()
    for ch in snippet:
        version += 1
        prev_line, prev_char = cur_line, cur_char
        session.change_document_range(uri, prev_line, prev_char, prev_line, prev_char, ch, version)
        if ch == "\n":
            cur_line += 1
            cur_char = 0
        else:
            cur_char += 1
        edits.append((prev_line, prev_char, cur_line, cur_char))
    _, _, type_ok = session.request("textDocument/documentSymbol", {"textDocument": {"uri": uri}}, timeout=timeout)
    type_lat_ms = (time.perf_counter_ns() - t0) / 1_000_000.0

    # 2. Rapid backspace burst (char-by-char incremental deletes across lines and broken syntax)
    t1 = time.perf_counter_ns()
    for prev_line, prev_char, end_line, end_char in reversed(edits):
        version += 1
        session.change_document_range(uri, prev_line, prev_char, end_line, end_char, "", version)
    _, _, bs_ok = session.request("textDocument/documentSymbol", {"textDocument": {"uri": uri}}, timeout=timeout)
    bs_lat_ms = (time.perf_counter_ns() - t1) / 1_000_000.0

    return version, type_lat_ms, type_ok, bs_lat_ms, bs_ok


def make_churn_source(iteration: int) -> str:
    return (
        f"module bench_{iteration % 5};\n"
        "import std::io;\n\n"
        "struct Vector2 { float x; float y; }\n"
        "fn Vector2 Vector2.add(&self, Vector2 other) {\n"
        "  return { .x = self.x + other.x, .y = self.y + other.y };\n"
        "}\n\n"
        "fn void Vector2.scale(&self, float factor) {\n"
        "  self.x *= factor;\n"
        "  self.y *= factor;\n"
        "}\n\n"
        "fn void run() {\n"
        f"  Vector2 v1 = {{ 1.0, {float(iteration)} }};\n"
        "  Vector2 v2 = { 3.0, 4.0 };\n"
        "  Vector2 v3 = v1.add(v2);\n"
        "  v3.scale(2.0);\n"
        "}\n"
    )


# ============================================================================
# Main Benchmark Execution
# ============================================================================

def main():
    parser = argparse.ArgumentParser(description="Performance & Reliability Benchmarking Harness for c3_ls.")
    parser.add_argument("--bin", default=DEFAULT_SERVER_BIN, help=f"Path to c3_ls binary (default: {DEFAULT_SERVER_BIN})")
    parser.add_argument("--root", default=DEFAULT_PROJECT_ROOT, help=f"Project root directory (default: {DEFAULT_PROJECT_ROOT})")
    parser.add_argument("--rounds", type=int, default=5, help="Rounds per file in latency benchmark (default: 5)")
    parser.add_argument("--cycles", type=int, default=1000, help="Cycles in endurance stress run (default: 1000)")
    parser.add_argument("--sla", type=float, default=50.0, help="p95 SLA threshold in ms to flag (default: 50.0)")
    parser.add_argument("--timeout", type=float, default=3.0, help="Timeout threshold in seconds for hangs (default: 3.0)")
    parser.add_argument("--skip-endurance", action="store_true", help="Skip the memory endurance test")
    parser.add_argument("--bench-save", action="store_true", help="Include didSave + c3c compiler diagnostics roundtrip")
    parser.add_argument("--json", metavar="FILE", help="Save complete telemetry report to JSON")
    parser.add_argument("--max-kb", type=float, default=256.0, help="Largest response in KB before an endpoint is flagged (default: 256)")
    parser.add_argument("--typed-per-file", type=int, default=2, help="Typed-identifier completion spots per file (default: 2)")

    args = parser.parse_args()

    files = load_project_files(args.root)
    if not files:
        print(f"Error: No .c3 files found in '{args.root}'.")
        sys.exit(1)

    total_lines = sum(f.line_count for f in files)
    total_bytes = sum(f.char_count for f in files)
    endpoints = build_endpoints()

    print("=" * 105)
    print("                              c3_ls Benchmark & Profiling Suite")
    print("=" * 105)
    print(f"Server Binary : {args.bin}")
    print(f"Workspace     : {args.root}")
    print(f"Codebase Size : {len(files)} files | {total_lines:,} lines | {total_bytes / 1024:.1f} KB")
    print(f"Configuration : {args.rounds} rounds/file | SLA Target (p95): < {args.sla:.1f} ms | Timeout: {args.timeout:.1f} s")
    print("=" * 105)

    suite_start = time.time()
    total_ops_counter = 0
    hang_counter = 0

    # ------------------------------------------------------------------------
    # Phase 1: Real-Codebase Latency, Tail Percentiles & SLA Validation
    # ------------------------------------------------------------------------
    print(f"\n[Phase 1/2] Latency & Throughput across {len(files)} files...")

    session = LspSession(args.bin, args.root)
    for f in files:
        session.open_document(f.uri, f.content)
    time.sleep(0.3)

    measurements: dict[str, list[float]] = {ep.name: [] for ep in endpoints}
    sizes: dict[str, list[int]] = {}
    calls: list[tuple[float, int, str, str]] = []

    def record(name: str, resp: dict[str, Any] | None, lat_ms: float, where: str):
        measurements.setdefault(name, []).append(lat_ms)
        size = (resp or {}).get("_bytes", 0)
        sizes.setdefault(name, []).append(size)
        calls.append((lat_ms, size, name, where))

    measurements["completionItem/resolve"] = []
    expr_resolution: dict[str, tuple[int, int]] = {}
    measurements["didChange (reparse)"] = []
    if args.bench_save:
        measurements["didSave (c3c roundtrip)"] = []
    anomalies: list[str] = []

    for round_idx in range(1, args.rounds + 1):
        for f in files:
            for ep in endpoints:
                params = ep.make_params(f)
                resp, lat_ms, ok = session.request(ep.method, params, timeout=args.timeout)
                total_ops_counter += 1

                if not ok:
                    hang_counter += 1
                    anomalies.append(f"HANG: {ep.name} on {f.rel_path} (>{args.timeout:.1f}s)")
                else:
                    pos = params.get("position")
                    record(ep.name, resp, lat_ms, f"{f.rel_path}:{pos['line'] + 1}:{pos['character'] + 1}" if pos else f.rel_path)

                if ep.name == "completion" and ok and resp:
                    items = (resp.get("result") or {}).get("items", [])
                    if items:
                        _, res_lat, res_ok = session.request("completionItem/resolve", items[0], timeout=args.timeout)
                        total_ops_counter += 1
                        if res_ok:
                            measurements["completionItem/resolve"].append(res_lat)

            # Edit + Reparse Roundtrip
            t0 = time.perf_counter_ns()
            session.change_document(f.uri, f.content + f"\n// bench_mutation_{round_idx}\n", version=round_idx + 1)
            _, _, ok = session.request("textDocument/documentSymbol", {"textDocument": {"uri": f.uri}}, timeout=args.timeout)
            t1 = time.perf_counter_ns()
            total_ops_counter += 1

            if not ok:
                hang_counter += 1
                anomalies.append(f"HANG: didChange reparse on {f.rel_path}")
            else:
                measurements["didChange (reparse)"].append((t1 - t0) / 1_000_000.0)

            # Optional: didSave + compiler diagnostic roundtrip
            if args.bench_save:
                session.save_document(f.uri)
                _, save_lat, save_ok = session.wait_for_notification("textDocument/publishDiagnostics", f.uri, timeout=args.timeout)
                total_ops_counter += 1
                if save_ok:
                    measurements["didSave (c3c roundtrip)"].append(save_lat)

    # Members of call, index, cast and operator results, as in `(a ^ b).rotr`
    # or `v[i].x`, at every such site of the project and the stdlib.
    for group, targets in (("project", [(f.uri, f.content) for f in files]), ("stdlib", load_stdlib_sources())):
        name = f"hover (expr, {group})"
        measurements[name] = []
        resolved = 0
        for uri, content in targets:
            for line, character in expr_member_positions(content):
                resp, lat_ms, ok = session.request("textDocument/hover", {
                    "textDocument": {"uri": uri},
                    "position": {"line": line, "character": character},
                }, timeout=args.timeout)
                total_ops_counter += 1
                if not ok:
                    hang_counter += 1
                    anomalies.append(f"HANG: {name} at {uri}:{line + 1}:{character + 1}")
                    continue
                record(name, resp, lat_ms, f"{uri}:{line + 1}:{character + 1}")
                if (((resp or {}).get("result") or {}).get("contents") or {}).get("value"):
                    resolved += 1
        expr_resolution[group] = (resolved, len(measurements[name]))

    # Completion while typing: right after the first letter of an identifier
    # used in code, where every symbol matching that letter is a candidate.
    name = "completion (typed ident)"
    for f in files:
        for line, character in typed_ident_positions(f.content, args.typed_per_file):
            resp, lat_ms, ok = session.request("textDocument/completion", {
                "textDocument": {"uri": f.uri},
                "position": {"line": line, "character": character},
            }, timeout=args.timeout)
            total_ops_counter += 1
            if not ok:
                hang_counter += 1
                anomalies.append(f"HANG: {name} at {f.rel_path}:{line + 1}:{character + 1}")
                continue
            record(name, resp, lat_ms, f"{f.rel_path}:{line + 1}:{character + 1}")

    # Output Results Table
    print("\n" + "-" * 125)
    print(f"{'Endpoint':<26} {'Calls':>6} {'Min':>9} {'Mean':>9} {'p50':>9} {'p90':>9} {'p95':>9} {'p99':>9} {'Max':>9} {'p95 KB':>8} {'Max KB':>8}  {'SLA':>4}")
    print("-" * 125)

    stats_summary = {}
    for name, samples in measurements.items():
        dist = compute_distribution(samples)
        stats_summary[name] = dist
        if dist["count"] == 0:
            continue

        kb = sorted(sizes.get(name, [0]))
        p95_kb = kb[min(len(kb) - 1, int(len(kb) * 0.95))] / 1024
        max_kb = kb[-1] / 1024
        sla_met = dist["p95"] <= args.sla and max_kb <= args.max_kb
        sla_mark = "\033[92mPASS\033[0m" if sla_met else "\033[93mWARN\033[0m"

        print(
            f"{name:<26} {dist['count']:>6} "
            f"{dist['min']:>7.2f}ms "
            f"{dist['mean']:>7.2f}ms "
            f"{dist['p50']:>7.2f}ms "
            f"{dist['p90']:>7.2f}ms "
            f"{dist['p95']:>7.2f}ms "
            f"{dist['p99']:>7.2f}ms "
            f"{dist['max']:>7.2f}ms "
            f"{p95_kb:>8.1f} {max_kb:>8.1f}  "
            f"{sla_mark}"
        )
    print("-" * 125)

    print("\n[Slowest requests]")
    for lat_ms, size, name, where in sorted(calls, reverse=True)[:5]:
        print(f"  • {lat_ms:>8.2f} ms {size / 1024:>8.1f} KB  {name:<26} {where}")
    print("\n[Largest responses]")
    for lat_ms, size, name, where in sorted(calls, key=lambda c: c[1], reverse=True)[:5]:
        print(f"  • {size / 1024:>8.1f} KB {lat_ms:>8.2f} ms  {name:<26} {where}")

    for group, (resolved, total) in expr_resolution.items():
        print(f"Expression members resolved ({group}): {resolved}/{total}")

    if anomalies:
        print("\n[!] Latency Anomalies Detected:")
        for a in anomalies[:10]:
            print(f"    • {a}")
        if len(anomalies) > 10:
            print(f"    ... and {len(anomalies) - 10} more.")

    sorted_files = sorted(files, key=lambda x: x.char_count, reverse=True)[:4]
    print("\n[Top Files Formatting Throughput]")
    for sf in sorted_files:
        file_lats = []
        for _ in range(3):
            _, lat, _ = session.request("textDocument/formatting", {
                "textDocument": {"uri": sf.uri},
                "options": {"tabSize": 4, "insertSpaces": False},
            })
            file_lats.append(lat)
        st = compute_distribution(file_lats)
        print(f"  • {sf.rel_path:<40} ({sf.line_count:>5,} lines): mean = {st['mean']:>5.2f} ms | p90 = {st['p90']:>5.2f} ms")

    session.close()

    # ------------------------------------------------------------------------
    # Phase 2: High-Frequency Mutation, Churn & RSS Memory Stability
    # ------------------------------------------------------------------------
    endurance_results = {}
    if not args.skip_endurance:
        print(f"\n[Phase 2/2] Memory Stability & Endurance ({args.cycles:,} churn cycles)...")
        churn_session = LspSession(args.bin, args.root)

        main_uri = Path(args.root).joinpath("virtual_bench_target.c3").as_uri()
        churn_session.open_document(main_uri, make_churn_source(0))

        for _ in range(20):
            churn_session.request("textDocument/completion", {
                "textDocument": {"uri": main_uri},
                "position": {"line": 15, "character": 5},
            })

        initial_rss = churn_session.get_rss_kb()
        print(f"  • Baseline RSS       : {initial_rss / 1024:.1f} MB ({initial_rss:,} KB)")

        endurance_t0 = time.time()
        endurance_ops = 0

        for i in range(1, args.cycles + 1):
            churn_session.change_document(main_uri, make_churn_source(i), version=i + 1)

            churn_session.request("textDocument/formatting", {"textDocument": {"uri": main_uri}, "options": {"tabSize": 4, "insertSpaces": False}})
            churn_session.request("textDocument/rangeFormatting", {
                "textDocument": {"uri": main_uri},
                "range": {"start": {"line": 4, "character": 0}, "end": {"line": 6, "character": 1}},
                "options": {"tabSize": 4, "insertSpaces": False},
            })
            churn_session.request("textDocument/semanticTokens/full", {"textDocument": {"uri": main_uri}})
            churn_session.request("textDocument/documentSymbol", {"textDocument": {"uri": main_uri}})
            churn_session.request("workspace/symbol", {"query": "Vector2"})
            churn_session.request("textDocument/inlayHint", {
                "textDocument": {"uri": main_uri},
                "range": {"start": {"line": 0, "character": 0}, "end": {"line": 25, "character": 0}},
            })
            churn_session.request("textDocument/foldingRange", {"textDocument": {"uri": main_uri}})
            churn_session.request("textDocument/hover", {"textDocument": {"uri": main_uri}, "position": {"line": 3, "character": 8}})
            churn_session.request("textDocument/definition", {"textDocument": {"uri": main_uri}, "position": {"line": 16, "character": 15}})
            churn_session.request("textDocument/signatureHelp", {"textDocument": {"uri": main_uri}, "position": {"line": 16, "character": 21}})

            comp_resp, _, _ = churn_session.request("textDocument/completion", {
                "textDocument": {"uri": main_uri},
                "position": {"line": 17, "character": 5},
            })
            endurance_ops += 11

            items = (comp_resp or {}).get("result", {}).get("items", [])
            if items:
                churn_session.request("completionItem/resolve", items[0])
                endurance_ops += 1

            churn_session.request("textDocument/references", {
                "textDocument": {"uri": main_uri},
                "position": {"line": 3, "character": 8},
                "context": {"includeDeclaration": True},
            })
            churn_session.request("textDocument/prepareRename", {
                "textDocument": {"uri": main_uri},
                "position": {"line": 3, "character": 8},
            })
            churn_session.request("textDocument/rename", {
                "textDocument": {"uri": main_uri},
                "position": {"line": 3, "character": 8},
                "newName": f"Vector2_{i}",
            })
            churn_session.request("textDocument/codeAction", {
                "textDocument": {"uri": main_uri},
                "range": {"start": {"line": 3, "character": 0}, "end": {"line": 3, "character": 10}},
                "context": {"diagnostics": []},
            })
            endurance_ops += 4

            if i % 50 == 0:
                c_uri = Path(args.root).joinpath(f"virtual_temp_{i}.c3").as_uri()
                churn_session.open_document(c_uri, f"module temp_{i};\nfn void temp_func() {{}}\n")
                churn_session.request("textDocument/documentSymbol", {"textDocument": {"uri": c_uri}})
                churn_session.close_document(c_uri)
                churn_session.notify("workspace/didChangeWatchedFiles", {
                    "changes": [{"uri": c_uri, "type": 3}]
                })
                endurance_ops += 2

            if i % 250 == 0:
                cur_rss = churn_session.get_rss_kb()
                delta_kb = cur_rss - initial_rss
                elapsed_cur = time.time() - endurance_t0
                print(f"  • Progress [{i:>4}/{args.cycles}] : RSS: {cur_rss / 1024:>5.1f} MB (delta: {delta_kb:>+6,} KB) | Throughput: {endurance_ops / elapsed_cur:5.1f} ops/s")

        endurance_time = time.time() - endurance_t0
        final_rss = churn_session.get_rss_kb()
        net_growth = final_rss - initial_rss
        growth_rate = (net_growth / endurance_ops) * 1000 if endurance_ops else 0.0

        total_ops_counter += endurance_ops
        churn_session.close()

        print(f"  • Final RSS          : {final_rss / 1024:.1f} MB (Net Delta: {net_growth:+d} KB)")
        print(f"  • Leak Growth Rate   : {growth_rate:.2f} KB / 1,000 requests")
        print(f"  • Churn Throughput   : {endurance_ops / endurance_time:.1f} ops/s ({endurance_ops:,} ops in {endurance_time:.1f}s)")

        endurance_results = {
            "initial_rss_kb": initial_rss,
            "final_rss_kb": final_rss,
            "net_growth_kb": net_growth,
            "leak_growth_rate_kb_per_1k": growth_rate,
            "throughput_ops_sec": endurance_ops / endurance_time,
        }

    # ------------------------------------------------------------------------
    # Overall Suite Verdict (original phases only, for direct comparability)
    # ------------------------------------------------------------------------
    total_elapsed = time.time() - suite_start
    overall_throughput = total_ops_counter / total_elapsed if total_elapsed > 0 else 0
    mem_ok = endurance_results.get("net_growth_kb", 0) <= 10_000

    # ------------------------------------------------------------------------
    # Incremental Typing & Backspace Bursts (isolated from baseline metrics)
    # ------------------------------------------------------------------------
    burst_measurements: dict[str, list[float]] = {
        "didChange (rapid typing)": [],
        "didChange (backspace)": [],
        "1everything (typing)": [],
        "1everything (backspace)": [],
    }
    burst_session = LspSession(args.bin, args.root)
    for f in files:
        burst_session.open_document(f.uri, f.content)
    time.sleep(0.3)

    burst_versions: dict[str, int] = {f.uri: 1 for f in files}
    for _ in range(args.rounds):
        for f in files:
            is_everything = f.rel_path.endswith("1everything.c3")
            burst_snippet = EVERYTHING_MID_SNIPPET if is_everything else DEFAULT_BURST_SNIPPET
            burst_marker = "BaseEntity truncated_entity = plyr;" if is_everything else None
            burst_reps = 5 if is_everything else 1
            type_key = "1everything (typing)" if is_everything else "didChange (rapid typing)"
            bs_key = "1everything (backspace)" if is_everything else "didChange (backspace)"
            for _ in range(burst_reps):
                ver, type_lat, type_ok, bs_lat, bs_ok = run_typing_and_backspace_burst(
                    burst_session,
                    f.uri,
                    f.content,
                    burst_versions[f.uri],
                    snippet=burst_snippet,
                    marker=burst_marker,
                    timeout=args.timeout,
                )
                burst_versions[f.uri] = ver
                if not type_ok:
                    hang_counter += 1
                    anomalies.append(f"HANG: {type_key} on {f.rel_path}")
                else:
                    burst_measurements[type_key].append(type_lat)
                if not bs_ok:
                    hang_counter += 1
                    anomalies.append(f"HANG: {bs_key} on {f.rel_path}")
                else:
                    burst_measurements[bs_key].append(bs_lat)
    burst_session.close()

    print("\n[Incremental Typing & Backspace Bursts]")
    print("-" * 105)
    print(f"{'Endpoint':<26} {'Calls':>6} {'Min':>9} {'Mean':>9} {'p50':>9} {'p90':>9} {'p95':>9} {'p99':>9} {'Max':>9}  {'SLA':>4}")
    print("-" * 105)
    for name, samples in burst_measurements.items():
        dist = compute_distribution(samples)
        stats_summary[name] = dist
        if dist["count"] == 0:
            continue
        sla_met = dist["p95"] <= args.sla
        sla_mark = "\033[92mPASS\033[0m" if sla_met else "\033[93mWARN\033[0m"
        print(
            f"{name:<26} {dist['count']:>6} "
            f"{dist['min']:>7.2f}ms "
            f"{dist['mean']:>7.2f}ms "
            f"{dist['p50']:>7.2f}ms "
            f"{dist['p90']:>7.2f}ms "
            f"{dist['p95']:>7.2f}ms "
            f"{dist['p99']:>7.2f}ms "
            f"{dist['max']:>7.2f}ms  "
            f"{sla_mark}"
        )
    print("-" * 105)

    print("\n" + "=" * 105)
    print("                                      Benchmark Summary")
    print("=" * 105)
    print(f"Total Operations : {total_ops_counter:,}")
    print(f"Total Time       : {total_elapsed:.2f} s")
    print(f"Mean Throughput  : {overall_throughput:.1f} ops/s")
    print(f"SLA Violations   : {len(anomalies)} queries exceeded threshold")
    print(f"Hangs / Timeouts : {hang_counter}")

    if not args.skip_endurance:
        mem_status = "\033[92mPASS (Bounded)\033[0m" if mem_ok else "\033[91mFAIL (Leak > 10MB)\033[0m"
        print(f"Memory Stability : {mem_status}")

    suite_pass = (hang_counter == 0) and mem_ok
    verdict = "\033[92mPASSED\033[0m" if suite_pass else "\033[91mFAILED\033[0m"
    print(f"Overall Verdict  : {verdict}")
    print("=" * 105)

    # Export JSON if requested
    if args.json:
        report = {
            "timestamp": time.time(),
            "server_bin": args.bin,
            "workspace": args.root,
            "files_count": len(files),
            "total_lines": total_lines,
            "total_ops": total_ops_counter,
            "elapsed_sec": total_elapsed,
            "overall_throughput_ops_sec": overall_throughput,
            "latency": stats_summary,
            "endurance": endurance_results,
            "passed": suite_pass,
        }
        out_path = Path(args.json)
        out_path.parent.mkdir(parents=True, exist_ok=True)
        out_path.write_text(json.dumps(report, indent=2), encoding="utf-8")
        print(f"[Export] Telemetry report saved to '{out_path.resolve()}'.\n")

    sys.exit(0 if suite_pass else 1)


if __name__ == "__main__":
    main()