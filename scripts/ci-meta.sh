#!/usr/bin/env bash
# 计算 CI 构建的版本与发布类型，结果写入 GITHUB_OUTPUT。
#
# 两种触发：
#   1. push 到 dev（或手动 dispatch 在 dev 上）：固定预发布标签 `dev-build`，
#      每次构建覆盖同一条 Release。版本形如 `0.0.5-pre.<dev序号>`。
#   2. push v* tag：按 tag 指向的提交与标签形态判定
#      - 提交在 origin/main 里 且 标签是 vX.Y.Z（无后缀）→ 正式版（非 prerelease）
#      - 提交只在 origin/dev 里，或标签带 -rc.1 这类后缀 → 预发布（prerelease）
#      - 提交两边都不在 → 报错，不猜归属
#
# **所有预发布版本号都带 `-pre` 后缀**（正式版不带）：
#   - dev 构建：`<基础版本>-pre.<dev序号>`，如 0.0.5-pre.1、0.0.5-pre.2
#     「dev序号」按当前基础版本重新计数：把 pubspec.yaml 的 version 改成该基础
#     版本的提交算 1，之后每多一个提交 +1；基础版本升级后从 1 重新开始
#   - 标签本身已带后缀（如 v0.0.5-rc.1）：保持原样，不再追加 -pre
#   - 无后缀标签但提交只在 dev（尚未进 main）：版本号补 `-pre`，如 v0.0.5 → 0.0.5-pre
#
# 输出（GITHUB_OUTPUT key=value）：
#   kind          dev | tag
#   version       给 Flutter --build-name 用（semver 形式）；预发布带 -pre 后缀
#   build_number  给 Flutter --build-number 用（整数，即 Android versionCode；始终取
#                 run_number，不随 dev 序号重置，保证安装包升级方向单调）
#   msix_version  MSIX 四段版本 a.b.c.d（d 取 run_number，保证递增）
#   release_tag   GitHub Release 用的标签：dev 固定 dev-build，否则是推送的 tag
#   is_prerelease true | false
#   artifact_base 产物文件名的前缀
#
# 本地调试：
#   GITHUB_REF_TYPE=branch GITHUB_REF=refs/heads/dev GITHUB_REF_NAME=dev \
#   GITHUB_SHA=$(git rev-parse HEAD) GITHUB_RUN_NUMBER=17 \
#   GITHUB_OUTPUT=/tmp/out bash scripts/ci-meta.sh
set -euo pipefail

write_out() {
  echo "$1=$2" >> "${GITHUB_OUTPUT:?GITHUB_OUTPUT 未设置}"
}

# 分类要用的远端分支引用必须先在本地。
# 缺哪个补哪个：CI 的 actions/checkout 默认只拉当前提交，两个分支引用都不在；
# 本地调试时它们通常已存在，不必再走一次网络。
ensure_refs() {
  local refspecs=()
  git rev-parse --verify --quiet origin/main >/dev/null || \
    refspecs+=('+refs/heads/main:refs/remotes/origin/main')
  git rev-parse --verify --quiet origin/dev >/dev/null || \
    refspecs+=('+refs/heads/dev:refs/remotes/origin/dev')
  if [ "${#refspecs[@]}" -gt 0 ]; then
    git fetch --no-tags origin "${refspecs[@]}" >/dev/null
  fi
  git rev-parse --verify --quiet origin/main >/dev/null
  git rev-parse --verify --quiet origin/dev >/dev/null
}

ref_type="${GITHUB_REF_TYPE:-}"
ref="${GITHUB_REF:-}"
ref_name="${GITHUB_REF_NAME:-}"
sha="${GITHUB_SHA:-}"
run_number="${GITHUB_RUN_NUMBER:-}"

case "$run_number" in
  ''|*[!0-9]*)
    echo "::error::GITHUB_RUN_NUMBER 必须是整数，实际为 '$run_number'" >&2
    exit 1
    ;;
esac

if [ "$ref_type" = "tag" ]; then
  kind=tag
  tag="$ref_name"
  case "$tag" in
    v*) ;;
    *)
      echo "::error::发布标签必须以 v 开头（如 v1.0.0），收到 '$tag'" >&2
      exit 1
      ;;
  esac

  raw_version="${tag#v}"
  if ! printf '%s' "$raw_version" | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.-]+)?$'; then
    echo "::error::标签 '$tag' 不是 vX.Y.Z 或 vX.Y.Z-预发布后缀 的形式" >&2
    exit 1
  fi

  ensure_refs
  in_main=false
  if git merge-base --is-ancestor "$sha" origin/main; then
    in_main=true
  fi
  if [ "$in_main" = false ] && ! git merge-base --is-ancestor "$sha" origin/dev; then
    echo "::error::标签 $tag 指向的提交 ($sha) 既不在 origin/main 也不在 origin/dev，拒绝猜测发布类型" >&2
    exit 1
  fi

  # 正式版必须同时满足：提交已进 main，且标签本身不带预发布后缀（如 -rc.1）。
  # dev 上的提交（尚未合入 main）一律是预发布。
  if [ "$in_main" = true ] && printf '%s' "$raw_version" | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+$'; then
    is_prerelease=false
    version="$raw_version"
  else
    is_prerelease=true
    # 预发布版本号一律带 -pre 后缀：标签自己已经带了预发布后缀（-rc.1 等）就
    # 原样保留，不与 -pre 叠加；无后缀但提交只在 dev 的，补上 -pre。
    case "$raw_version" in
      *-*) version="$raw_version" ;;
      *) version="${raw_version}-pre" ;;
    esac
  fi

  release_tag="$tag"
  artifact_base="todolistclient-$tag"
else
  # 分支触发只接受 dev：main 只通过推送 tag 发布，避免每次提交都覆盖最新版本。
  if [ "$ref" != "refs/heads/dev" ]; then
    echo "::error::分支触发只允许 dev（收到 ref=$ref）。main 请通过推送 v* 标签发布；手动触发请切到 dev 分支" >&2
    exit 1
  fi

  kind=dev
  is_prerelease=true
  release_tag="dev-build"
  artifact_base="todolistclient-dev"

  base_ver=$(sed -n -E 's/^version: *([0-9]+\.[0-9]+\.[0-9]+).*/\1/p' pubspec.yaml | head -1)
  if [ -z "$base_ver" ]; then
    echo "::error::无法从 pubspec.yaml 读取基础版本（需要形如 version: 0.0.5+1）" >&2
    exit 1
  fi
  # dev 构建的流水号按「当前基础版本」重新计数：上一次把 pubspec.yaml 的
  # version 改成这个基础版本的提交算第 1 个，之后每多一个提交 +1。
  # 这样基础版本一升（0.0.4 → 0.0.5），预发布编号从 0.0.5-pre.1 重新开始，
  # 而不是跟着 GITHUB_RUN_NUMBER 越涨越长。
  # git log -S 在这里不可用：它会命中「加入该版本号」的提交（通常是更早的
  # 一次改版），-G 正则里的 ^ / * 也在不同 grep 实现下表现不一致；
  # 改为遍历 pubspec.yaml 的提交历史，找第一个出现该基础版本的行。
  bump_commit=""
  while read -r commit; do
    if git show "$commit:pubspec.yaml" 2>/dev/null | grep -Eq "^version: *${base_ver}\+"; then
      bump_commit="$commit"
      break
    fi
  done < <(git log --format=%H -- pubspec.yaml)
  if [ -n "$bump_commit" ] && git merge-base --is-ancestor "$bump_commit" HEAD 2>/dev/null; then
    dev_serial=$(( $(git rev-list --count "$bump_commit..HEAD") + 1 ))
  else
    dev_serial="$run_number"
  fi
  version="${base_ver}-pre.${dev_serial}"
fi

build_number="$run_number"

# MSIX 版本必须四段纯数字、每段 0..65535。前三段取 version 的数字前缀，
# 第四段用 run_number：dev 与 tag 构建共享同一条递增序列，保证升级包版本更大。
numeric_ver=$(printf '%s' "$version" | sed -E 's/^([0-9]+\.[0-9]+\.[0-9]+).*/\1/')
IFS=. read -r major minor patch <<< "$numeric_ver"
if [ "$run_number" -gt 65535 ]; then
  echo "::error::run_number=$run_number 超过 MSIX 版本第四段上限 65535，需要调整版本策略" >&2
  exit 1
fi
msix_version="${major}.${minor}.${patch}.${run_number}"

write_out kind "$kind"
write_out version "$version"
write_out build_number "$build_number"
write_out msix_version "$msix_version"
write_out release_tag "$release_tag"
write_out is_prerelease "$is_prerelease"
write_out artifact_base "$artifact_base"
