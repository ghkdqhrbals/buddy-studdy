#!/usr/bin/env python3

import base64
import json
import os
import re
import sys
import time
import urllib.error
import urllib.request
from datetime import datetime, timedelta, timezone
from pathlib import Path


SLACK_API_URL = "https://slack.com/api/chat.postMessage"
SOURCE_REPO = "ghkdqhrbals/buddy-studdy"
STORE_ID = 6774108938
BUNDLE_ID = "io.github.ghkdqhrbals.StudyMate"
STORE_URL = f"https://apps.apple.com/kr/app/id{STORE_ID}"
KST = timezone(timedelta(hours=9))
DEPLOY_REPO = "ghkdqhrbals/personal-deploy"
HISTORY_BRANCH = "ios-release-history"
POLL_INTERVAL_SECONDS = 20
MAX_POLLS = 90


def required(name: str) -> str:
    value = os.environ.get(name, "").strip()
    if not value:
        raise RuntimeError(f"Missing required deployment value: {name}")
    return value


def request_json(
    url: str,
    *,
    method: str = "GET",
    headers: dict[str, str] | None = None,
    payload: dict | None = None,
) -> dict:
    body = None if payload is None else json.dumps(payload).encode("utf-8")
    request = urllib.request.Request(
        url,
        data=body,
        method=method,
        headers={
            "Accept": "application/json",
            "User-Agent": "BuddyStudy-Deploy",
            **(headers or {}),
        },
    )
    with urllib.request.urlopen(request, timeout=30) as response:
        return json.loads(response.read().decode("utf-8"))


def post_webhook(url: str, payload: dict) -> None:
    request = urllib.request.Request(
        url,
        data=json.dumps(payload).encode("utf-8"),
        method="POST",
        headers={"Content-Type": "application/json"},
    )
    with urllib.request.urlopen(request, timeout=30) as response:
        response.read()


def post_slack(token: str, payload: dict) -> dict:
    response = request_json(
        SLACK_API_URL,
        method="POST",
        headers={
            "Authorization": f"Bearer {token}",
            "Content-Type": "application/json; charset=utf-8",
        },
        payload=payload,
    )
    if not response.get("ok"):
        raise RuntimeError(f"Slack chat.postMessage failed: {response.get('error', 'unknown_error')}")
    return response


def checked(label: str, value: str, pattern: str) -> str:
    if not re.fullmatch(pattern, value):
        raise RuntimeError(f"Invalid {label}")
    return value


def release_version(value: str) -> str:
    return checked("iOS version", value, r"[0-9]{1,6}(?:\.[0-9]{1,6}){1,2}")


def bullets(notes: str) -> str:
    """Only user-facing copy enters the plain-text block, never review or test credentials."""
    lines = []
    for line in notes.splitlines():
        line = re.sub(r"^\s*(?:[-*•]|\d+[.)])\s+", "", line).strip()
        if not line:
            continue
        for part in re.split(r"(?<=[.!?。])\s+", line):
            part = " ".join(part.split())
            if part and part not in lines:
                lines.append(part)
    text = "\n".join(f"• {part}" for part in lines)
    return text if len(text) <= 1800 else text[:1799].rstrip() + "…"


def source_file(sha: str, path: str) -> str:
    checked("source SHA", sha, r"[a-f0-9]{40}")
    url = f"https://raw.githubusercontent.com/{SOURCE_REPO}/{sha}/{path}"
    with urllib.request.urlopen(url, timeout=10) as response:
        return response.read(1024 * 1024).decode("utf-8")


def planned_notes(version: str, sha: str, override: str = "") -> str:
    """A manual version override must not inherit the previous version's copy."""
    if override.strip():
        return bullets(override)
    try:
        project = source_file(sha, "StudyMate.xcodeproj/project.pbxproj")
        versions = re.findall(r"(?m)^\s*MARKETING_VERSION = ([^;]+);", project)
        if versions and versions[-1] == version:
            data = json.loads(source_file(sha, "app-store/metadata/version-localizations.json"))
            localized = data.get("ko") if isinstance(data, dict) else None
            notes = localized.get("whatsNew") if isinstance(localized, dict) else None
            if isinstance(notes, str) and notes.strip():
                return bullets(notes)
    except (OSError, ValueError) as error:
        print(f"Could not read the release commit's public notes ({type(error).__name__}).", file=sys.stderr)
    return "이 버전의 업데이트 문구가 없습니다. 아래 변경 코드에서 확인해 주세요."


def summary_payload(
    *,
    channel_id: str | None,
    version: str,
    build: str,
    targets: str,
    source_sha: str,
    source_ref: str,
    run_url: str,
    run_id: str,
    notes: str = "",
    published_at: str = "",
) -> dict:
    release_version(version)
    checked("build", build, r"[1-9][0-9]{0,11}")
    checked("source SHA", source_sha, r"[a-f0-9]{40}")
    checked("run ID", run_id, r"[1-9][0-9]{0,19}")
    title = f"BuddyStudy iOS {version} · 빌드 {build}"
    if published_at:
        status = "App Store 출시 완료"
        subtitle = f"한국 App Store · {published_at} KST"
    else:
        status = "배포 준비"
        subtitle = " · ".join(item.strip() for item in targets.split(",") if item.strip())
    links = []
    if published_at:
        links.append(f"<{STORE_URL}|App Store>")
    links.extend([
        f"<{run_url}|GitHub Actions>",
        f"<https://github.com/{SOURCE_REPO}/commit/{source_sha}|변경 코드 {source_sha[:8]}>",
    ])
    if published_at:
        links.append(f"<https://github.com/{DEPLOY_REPO}/tree/{HISTORY_BRANCH}|배포 이력>")
    blocks = [{
        "type": "section",
        "text": {"type": "plain_text", "text": f"{title} · {status}\n{subtitle[:300]}", "emoji": False},
    }]
    if notes:
        blocks.append({
            "type": "section",
            "text": {"type": "plain_text", "text": f"이번 버전에서 달라진 점\n{notes}", "emoji": False},
        })
    blocks.append({
        "type": "context",
        "elements": [{"type": "mrkdwn", "text": " · ".join(links)}],
    })
    payload = {
        "text": f"iOS 배포 · {version} ({build}) · {status}",
        "unfurl_links": False,
        "unfurl_media": False,
        "attachments": [{"color": "#2EB67D" if published_at else "#4678B4", "blocks": blocks}],
    }
    if channel_id:
        payload["channel"] = channel_id
        payload["metadata"] = {
            "event_type": "buddystudy_ios_deployment",
            "event_payload": {
                "source_run_id": run_id,
                "phase": "released" if published_at else "planned",
                "version": version,
                "build": build,
            },
        }
    return payload


def reply_payload(channel_id: str, thread_ts: str, text: str) -> dict:
    return {
        "channel": channel_id,
        "thread_ts": thread_ts,
        "reply_broadcast": False,
        "unfurl_links": False,
        "unfurl_media": False,
        "text": text,
    }


def workflow_jobs(source_repository: str, source_run_id: str) -> list[dict]:
    response = request_json(
        (
            f"https://api.github.com/repos/{source_repository}/actions/runs/"
            f"{source_run_id}/jobs?per_page=100"
        )
    )
    return response.get("jobs", [])


def job_by_name(jobs: list[dict], name: str) -> dict | None:
    return next((job for job in jobs if job.get("name") == name), None)


def step_by_name(job: dict | None, name: str) -> dict | None:
    if not job:
        return None
    return next((step for step in job.get("steps", []) if step.get("name") == name), None)


def failed_part(build_job: dict | None, upload_job: dict | None) -> tuple[str, str] | None:
    for label, job in (("IPA 빌드", build_job), ("TestFlight 업로드", upload_job)):
        if job and job.get("conclusion") in {"failure", "cancelled", "timed_out"}:
            return label, job["conclusion"]
    return None


def monitor_thread(
    *,
    token: str,
    channel_id: str,
    thread_ts: str,
    source_repository: str,
    source_run_id: str,
    run_url: str,
    upload_enabled: bool,
) -> int:
    sent: set[str] = set()

    def reply(key: str, text: str) -> None:
        if key in sent:
            return
        post_slack(token, reply_payload(channel_id, thread_ts, text))
        sent.add(key)

    for _ in range(MAX_POLLS):
        try:
            jobs = workflow_jobs(source_repository, source_run_id)
        except (OSError, ValueError) as error:
            print(f"Retrying workflow status after {type(error).__name__}.", file=sys.stderr)
            time.sleep(POLL_INTERVAL_SECONDS)
            continue
        build_job = job_by_name(jobs, "Build Signed iOS IPA")
        upload_job = job_by_name(jobs, "Upload iOS IPA to TestFlight")

        failure = failed_part(build_job, upload_job)
        if failure:
            label, conclusion = failure
            result = "취소" if conclusion == "cancelled" else "실패"
            reply("failure", f"❌ {label} {result}\n<{run_url}|실행 보기>")
            return 1

        build_step = step_by_name(build_job, "Build iOS debug target")
        if build_step and build_step.get("status") == "in_progress":
            reply("build_started", "1/4 · 빌드 검증 중")

        archive_step = step_by_name(build_job, "Archive iOS app")
        if archive_step and archive_step.get("status") == "in_progress":
            reply("archive_started", "2/4 · 서명 아카이브 생성 중")

        if build_job and build_job.get("conclusion") == "success":
            reply("build_completed", "3/4 · IPA 준비 완료")

        upload_step = step_by_name(upload_job, "Upload to App Store Connect for TestFlight")
        if upload_step and upload_step.get("status") == "in_progress":
            reply("upload_started", "4/4 · TestFlight 업로드 중")

        if upload_job and upload_job.get("conclusion") == "success":
            reply(
                "upload_completed",
                f"✅ TestFlight 접수 완료\nApple 처리 중 · <{run_url}|실행 보기>",
            )
            return 0

        if not upload_enabled and build_job and build_job.get("conclusion") == "success":
            reply("artifact_completed", f"✅ IPA 생성 완료\n<{run_url}|실행 보기>")
            return 0

        if upload_job and upload_job.get("conclusion") == "skipped" and build_job and build_job.get("conclusion") == "success":
            reply("upload_skipped", f"✅ IPA 생성 완료\nTestFlight 생략 · <{run_url}|실행 보기>")
            return 0

        time.sleep(POLL_INTERVAL_SECONDS)

    reply("timeout", f"⚠️ 상태 추적 시간이 초과됐습니다 · <{run_url}|실행 보기>")
    return 1


def public_release(version: str) -> tuple[str, str]:
    data = request_json(f"https://itunes.apple.com/lookup?id={STORE_ID}&country=kr")
    matches = [row for row in data["results"]
               if row.get("trackId") == STORE_ID and row.get("bundleId") == BUNDLE_ID
               and row.get("version") == version]
    if len(matches) != 1:
        raise RuntimeError("The Korean App Store does not yet list this exact iOS version.")
    item = matches[0]
    released = datetime.fromisoformat(item["currentVersionReleaseDate"].replace("Z", "+00:00"))
    if not released.tzinfo or released > datetime.now(timezone.utc):
        raise RuntimeError("Invalid or future App Store release date.")
    notes = item.get("releaseNotes")
    if not isinstance(notes, str) or not notes.strip():
        raise RuntimeError("Missing public App Store release notes.")
    return released.astimezone(KST).isoformat(), bullets(notes)


def history_address(version: str) -> str:
    return f"https://api.github.com/repos/{DEPLOY_REPO}/contents/ios/{release_version(version)}.json"


def history_headers() -> dict:
    if required("GITHUB_REPOSITORY") != DEPLOY_REPO:
        raise RuntimeError("Release receipts belong in the private deployment repository.")
    return {"Authorization": "Bearer " + required("GH_TOKEN"), "Content-Type": "application/json"}


def already_recorded(version: str) -> bool:
    try:
        result = request_json(f"{history_address(version)}?ref={HISTORY_BRANCH}", headers=history_headers())
    except urllib.error.HTTPError as error:
        if error.code == 404:
            return False
        raise
    receipt = json.loads(base64.b64decode(result["content"]))
    if receipt.get("version") == version and receipt.get("delivery") in {"sent", "historical"}:
        return True
    raise RuntimeError("Unresolved iOS delivery. Check Slack and the private receipt before retrying.")


def write_receipt(receipt: dict, previous_sha: str | None = None) -> str:
    # GitHub rejects a second create without the file SHA. Reserve before
    # posting so even simultaneous dispatches cannot send duplicate messages.
    version = receipt["version"]
    body = {
        "branch": HISTORY_BRANCH,
        "message": f"iOS {version} Slack {receipt['delivery']}",
        "content": base64.b64encode(
            (json.dumps(receipt, ensure_ascii=False, indent=2) + "\n").encode()
        ).decode(),
    }
    if previous_sha:
        body["sha"] = previous_sha
    result = request_json(history_address(version), method="PUT", headers=history_headers(), payload=body)
    return result["content"]["sha"]


def report(payload: dict) -> None:
    text = "\n\n".join(block["text"]["text"] for block in payload["attachments"][0]["blocks"]
                       if block["type"] == "section")
    path = os.environ.get("GITHUB_STEP_SUMMARY")
    if path:
        # Render external text literally in GitHub's Markdown summary.
        with Path(path).open("a", encoding="utf-8") as summary:
            summary.write("\n".join("    " + line for line in text.splitlines()) + "\n")
    else:
        print(json.dumps(payload, ensure_ascii=False, indent=2))


def main() -> int:
    version = release_version(required("RELEASE_VERSION"))
    build = checked("build", required("RELEASE_BUILD_NUMBER"), r"[1-9][0-9]{0,11}")
    source_repository = required("SOURCE_REPOSITORY")
    source_sha = checked("source SHA", required("SOURCE_SHA"), r"[a-f0-9]{40}")
    source_run_id = checked("run ID", required("SOURCE_RUN_ID"), r"[1-9][0-9]{0,19}")
    if source_repository != SOURCE_REPO:
        raise RuntimeError("Unsupported deployment source.")
    phase = checked("phase", os.environ.get("RELEASE_PHASE", "planned"), r"planned|released")
    released = phase == "released"
    preview = os.environ.get("PREVIEW_ONLY", "true" if released else "false") != "false"
    run_url = f"https://github.com/{SOURCE_REPO}/actions/runs/{source_run_id}"
    bot_token = os.environ.get("DEPLOY_SLACK_BOT_TOKEN", "").strip()
    channel_id = os.environ.get("DEPLOY_SLACK_CHANNEL_ID", "").strip()
    upload_enabled = os.environ.get("UPLOAD_ENABLED", "false") == "true"
    released_at = ""
    if released:
        if not preview and already_recorded(version):
            print(f"iOS {version} was already recorded. No Slack post.")
            return 0
        released_at, notes = public_release(version)
        run = request_json(f"https://api.github.com/repos/{SOURCE_REPO}/actions/runs/{source_run_id}")
        if (str(run.get("run_number")) != build or run.get("head_sha") != source_sha
                or run.get("path") != ".github/workflows/release.yml" or run.get("status") != "completed"):
            raise RuntimeError("The source run does not match the verified release.")
    else:
        notes = planned_notes(version, source_sha, os.environ.get("RELEASE_NOTES_KO", ""))
    payload = summary_payload(
        channel_id=channel_id if bot_token else None, version=version, build=build,
        targets="" if released else required("DEPLOYMENT_TARGETS"),
        source_sha=source_sha, source_ref=os.environ.get("SOURCE_REF", ""),
        run_url=run_url, run_id=source_run_id, notes=notes,
        published_at=datetime.fromisoformat(released_at).strftime("%Y-%m-%d %H:%M") if released else "",
    )
    report(payload)
    if preview:
        return 0
    if released:
        if not bot_token or not channel_id:
            raise RuntimeError("App Store announcements require the configured Slack bot and channel.")
        receipt = {
            "version": version, "build": build, "released_at": released_at, "changes": notes.splitlines(),
            "source_sha": source_sha, "run_url": run_url, "store_url": STORE_URL,
            "channel": channel_id, "delivery": "reserved",
        }
        reservation = write_receipt(receipt)
        response = post_slack(bot_token, payload)
        if not response.get("ts") or response.get("channel") != channel_id:
            raise RuntimeError("Check the reserved receipt. Slack did not confirm the requested channel.")
        receipt.update(delivery="sent", message_ts=response["ts"])
        write_receipt(receipt, reservation)
        print(f"Announced iOS {version} ({build}) and saved the delivery receipt.")
        return 0
    if bot_token and channel_id:
        response = post_slack(bot_token, payload)
        thread_ts = response.get("ts")
        if not thread_ts:
            raise RuntimeError("Slack did not return a parent message timestamp.")
        return monitor_thread(
            token=bot_token,
            channel_id=channel_id,
            thread_ts=thread_ts,
            source_repository=source_repository,
            source_run_id=source_run_id,
            run_url=run_url,
            upload_enabled=upload_enabled,
        )

    webhook_url = (
        os.environ.get("DEPLOY_SLACK_WEBHOOK_URL", "").strip()
        or os.environ.get("LEGACY_SLACK_WEBHOOK_URL", "").strip()
    )
    if not webhook_url:
        raise RuntimeError(
            "Missing DEPLOY_SLACK_BOT_TOKEN/DEPLOY_SLACK_CHANNEL_ID and webhook fallback."
        )

    post_webhook(webhook_url, payload)
    print(
        "DEPLOY_SLACK_BOT_TOKEN is unavailable; posted only the compact parent summary.",
        file=sys.stderr,
    )
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except (RuntimeError, OSError, ValueError, KeyError) as error:
        print(f"Deployment Slack notification failed: {error}", file=sys.stderr)
        raise SystemExit(1)
