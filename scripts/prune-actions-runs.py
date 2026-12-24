#!/usr/bin/env python3
"""按「分支」清理 GitHub Actions 运行记录：每个 workflow 的每个分支只保留最近 N 条。

GitHub 没有「每个分支保留 N 条运行记录」的开关：retention-days 控制的是
产物与日志的保存天数，不控制运行列表的条目数。因此只能调用 API 删除。

分组规则：
  - 分支触发的运行（head_branch 是仓库的分支名，如 dev / main）→ 按该分支分组；
  - tag 触发的运行（head_branch 是 tag 名，如 v1.0.0）→ 全部归入 `tags` 一组。
    否则每个 tag 名都是一组、永远只删不掉，release 记录会无限堆积。

约束：
  - 只删 status=completed 的记录，不碰 in_progress / queued；
  - 「本次正在运行的那一条」不算进保留额度（RUN_ID 计入保留区），
    否则 KEEP=5 最终会剩 6 条；
  - 只处理 state=active 的 workflow。

环境变量：
  GH_TOKEN       具备 actions:write 的令牌（workflow 里用 github.token 即可）
  REPO           owner/repo
  KEEP           每个 workflow 每个分支保留的条数，默认 5
  RUN_ID         当前运行的 run id（workflow 里用 github.run_id）
  SELF_WORKFLOW_ID  当前运行的 workflow id（可选，未传会按 RUN_ID 反查）
  DRY_RUN        设为 1 时只打印计划不删除
  GITHUB_STEP_SUMMARY  存在时写 Markdown 摘要

退出码：0 全部成功；1 有删除请求失败。
"""

from __future__ import annotations

import json
import os
import sys
import urllib.error
import urllib.request

API = "https://api.github.com"
COUNT_LIMIT = 500


def api(method: str, path: str, token: str) -> tuple[int, object]:
    req = urllib.request.Request(
        API + path,
        method=method,
        headers={
            "Authorization": f"Bearer {token}",
            "Accept": "application/vnd.github+json",
            "X-GitHub-Api-Version": "2022-11-28",
            "User-Agent": "todolistclient-prune-runs",
        },
    )
    try:
        with urllib.request.urlopen(req, timeout=30) as resp:
            body = resp.read()
            return resp.status, json.loads(body) if body.strip() else None
    except urllib.error.HTTPError as exc:
        return exc.code, None
    except urllib.error.URLError as exc:
        print(f"网络错误: {exc}", file=sys.stderr)
        return 0, None


def list_branch_names(repo: str, token: str) -> set[str]:
    names: set[str] = set()
    page = 1
    while True:
        code, data = api("GET", f"/repos/{repo}/branches?per_page=100&page={page}", token)
        if code != 200 or not isinstance(data, list):
            break
        for b in data:
            name = b.get("name")
            if name:
                names.add(name)
        if len(data) < 100:
            break
        page += 1
    if not names:
        # 读不到分支列表时退回已知的两个分支；tag 组仍会合并处理，
        # 不会因为读失败变成「每个 tag 一组」。
        names = {"main", "dev"}
    return names


def group_runs(
    repo: str,
    wf_id: int,
    keep: int,
    branches: set[str],
    token: str,
    self_in_wf: bool,
    self_group: str | None,
) -> tuple[dict[str, list[dict]], dict[str, int]]:
    """取某个 workflow 的已完成运行，按分组返回「待删列表」与「各组总数」。"""
    stale: dict[str, list[dict]] = {}
    totals: dict[str, int] = {}
    keep_left: dict[str, int] = {}

    page = 1
    per_page = 100
    while True:
        code, data = api(
            "GET",
            f"/repos/{repo}/actions/workflows/{wf_id}/runs"
            f"?per_page={per_page}&status=completed&page={page}",
            token,
        )
        if code != 200 or not isinstance(data, dict):
            break
        items = data.get("workflow_runs", [])
        if not items:
            break

        for r in items:
            hb = r.get("head_branch") or ""
            group = hb if hb in branches else "tags"
            totals[group] = totals.get(group, 0) + 1
            if group not in keep_left:
                # 当前运行属于该 workflow 且属于该组时，它已占掉一个名额。
                keep_left[group] = max(0, keep - 1) if (self_in_wf and self_group == group) else keep
            if keep_left[group] > 0:
                keep_left[group] -= 1
                continue
            if r.get("status") != "completed":
                continue
            stale.setdefault(group, []).append(r)

        if len(items) < per_page:
            break
        page += 1
        if page > 30:  # 防御：最多翻 3000 条
            break

    return stale, totals


def write_summary(lines: list[str]) -> None:
    path = os.environ.get("GITHUB_STEP_SUMMARY", "").strip()
    if not path:
        return
    try:
        with open(path, "a", encoding="utf-8") as fh:
            fh.write("\n".join(lines) + "\n")
    except OSError as exc:
        print(f"警告: 写 step summary 失败: {exc}", file=sys.stderr)


def main() -> int:
    token = os.environ.get("GH_TOKEN", "").strip()
    repo = os.environ.get("REPO", "").strip()
    dry_run = os.environ.get("DRY_RUN", "") == "1"

    try:
        keep = int(os.environ.get("KEEP", "5"))
    except ValueError:
        print("错误: KEEP 必须是整数", file=sys.stderr)
        return 2
    if keep < 1:
        print("错误: KEEP 至少为 1", file=sys.stderr)
        return 2

    try:
        self_run_id = int(os.environ.get("RUN_ID", "") or 0)
    except ValueError:
        self_run_id = 0
    self_wf_id = os.environ.get("SELF_WORKFLOW_ID", "").strip()

    if not token:
        print("错误: 缺少环境变量 GH_TOKEN", file=sys.stderr)
        return 2
    if not repo or "/" not in repo:
        print("错误: REPO 必须形如 owner/repo", file=sys.stderr)
        return 2

    code, data = api("GET", f"/repos/{repo}/actions/workflows?per_page=100", token)
    if code != 200 or not isinstance(data, dict):
        print(f"错误: 读取 workflow 列表失败 (HTTP {code})", file=sys.stderr)
        return 1

    branches = list_branch_names(repo, token)
    print(f"分支列表: {sorted(branches)}")

    targets = [w for w in data.get("workflows", []) if w.get("state") == "active"]

    # 本次运行属于哪个 workflow、哪个分组。
    current_wf_id: int | None = None
    current_group: str | None = None
    if self_run_id:
        if self_wf_id.isdigit():
            current_wf_id = int(self_wf_id)
        code, run_info = api("GET", f"/repos/{repo}/actions/runs/{self_run_id}", token)
        if code == 200 and isinstance(run_info, dict):
            current_wf_id = run_info.get("workflow_id") or current_wf_id
            hb = run_info.get("head_branch") or ""
            current_group = hb if hb in branches else "tags"
        if current_wf_id:
            print(f"本次运行 {self_run_id} → workflow {current_wf_id}，分组 {current_group}，已计入保留名额")

    total_deleted = 0
    failures = 0
    rows: list[tuple[str, str, int, int]] = []

    for wf in targets:
        wf_id = wf["id"]
        name = wf.get("name") or str(wf_id)
        stale, totals = group_runs(
            repo, wf_id, keep, branches, token,
            self_in_wf=(current_wf_id == wf_id),
            self_group=current_group if current_wf_id == wf_id else None,
        )
        if not stale:
            for group, total in sorted(totals.items()):
                print(f"{name} [{group}]: 无需清理（已完成 {total} 条）")
                rows.append((name, group, total, 0))
            continue

        for group, runs in sorted(stale.items()):
            deleted = 0
            for run in runs:
                run_id = run["id"]
                if dry_run:
                    print(f"{name} [{group}]: [dry-run] 将删除 run {run_id} ({run.get('created_at')})")
                    deleted += 1
                    continue
                code, _ = api("DELETE", f"/repos/{repo}/actions/runs/{run_id}", token)
                if code in (204, 404):
                    deleted += 1
                else:
                    print(f"{name} [{group}]: 删除 run {run_id} 失败 (HTTP {code})", file=sys.stderr)
                    failures += 1
            remaining = totals.get(group, 0) - deleted
            print(f"{name} [{group}]: 保留 {keep} 条，删除 {deleted} 条，剩余 {remaining} 条")
            total_deleted += deleted
            rows.append((name, group, remaining, deleted))

    print("-" * 40)
    suffix = "（dry-run，未实际删除）" if dry_run else ""
    print(f"共删除 {total_deleted} 条运行记录{suffix}")
    if failures:
        print(f"有 {failures} 个操作失败", file=sys.stderr)

    summary = [
        "### 运行记录清理",
        "",
        f"- 每个 workflow 每个分支保留：{keep} 条",
        f"- 本次删除：{total_deleted} 条" + ("（dry-run）" if dry_run else ""),
        "",
        "| Workflow | 分支/分组 | 删除 | 清理后剩余 |",
        "| --- | --- | ---: | ---: |",
    ]
    summary.extend(f"| {name} | {group} | {deleted} | {remaining} |" for name, group, remaining, deleted in rows)
    if failures:
        summary.extend(["", f"> {failures} 个删除请求失败，详见日志"])
    write_summary(summary)

    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
