import base64
import importlib.util
import json
import os
from pathlib import Path
import unittest
import urllib.error
from unittest.mock import call, patch

SCRIPT_PATH = Path(__file__).resolve().parents[1] / "scripts" / "notify_ios_release.py"
SPEC = importlib.util.spec_from_file_location("notify_ios_release", SCRIPT_PATH)
assert SPEC is not None and SPEC.loader is not None
ios = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(ios)

SHA = "a" * 40
ENV = {
    "RELEASE_VERSION": "1.3.2", "RELEASE_BUILD_NUMBER": "129",
    "DEPLOYMENT_TARGETS": "iOS 서명 IPA, TestFlight", "UPLOAD_ENABLED": "true",
    "SOURCE_REPOSITORY": ios.SOURCE_REPO, "SOURCE_SHA": SHA, "SOURCE_RUN_ID": "321",
    "DEPLOY_SLACK_BOT_TOKEN": "test", "DEPLOY_SLACK_CHANNEL_ID": "C123",
    "GITHUB_REPOSITORY": ios.DEPLOY_REPO, "GH_TOKEN": "fake",
}
STORE = {
    "trackId": ios.STORE_ID, "bundleId": ios.BUNDLE_ID,
    "version": "1.3.2", "currentVersionReleaseDate": "2026-01-04T20:36:56Z",
    "releaseNotes": "직접 쓴 답변을 수정할 수 있습니다. 여러 항목을 선택할 수 있습니다.",
}
RUN = {"run_number": 129, "head_sha": SHA, "path": ".github/workflows/release.yml", "status": "completed"}


class NotifyIosReleaseTest(unittest.TestCase):
    def setUp(self):
        env = patch.dict(os.environ, ENV, clear=True)
        env.start()
        self.addCleanup(env.stop)
        for name in ["request_json", "post_slack", "post_webhook", "report", "source_file"]:
            mock = patch.object(ios, name)
            setattr(self, name, mock.start())
            self.addCleanup(mock.stop)
        self.post_slack.return_value = {"ok": True, "ts": "123.42", "channel": "C123"}
        self.source_file.side_effect = [
            "MARKETING_VERSION = 1.0.16;\n MARKETING_VERSION = 1.3.2;",
            json.dumps({"ko": {"whatsNew": STORE["releaseNotes"], "description": "unrelated"}}),
        ]

    def test_planned_uses_only_Korean_public_copy_for_the_exact_commit_and_threads_updates(self):
        with patch.object(ios, "monitor_thread", return_value=0) as monitor:
            self.assertEqual(ios.main(), 0)
        self.assertEqual(self.source_file.call_args_list, [
            call(SHA, "StudyMate.xcodeproj/project.pbxproj"),
            call(SHA, "app-store/metadata/version-localizations.json"),
        ])
        payload = self.post_slack.call_args.args[1]
        self.assertEqual(payload["text"], "iOS 배포 · 1.3.2 (129) · 배포 준비")
        self.assertEqual(payload["channel"], "C123")
        self.assertEqual(payload["metadata"]["event_payload"]["source_run_id"], "321")
        blocks = payload["attachments"][0]["blocks"]
        self.assertIn("iOS 서명 IPA · TestFlight", blocks[0]["text"]["text"])
        self.assertEqual(blocks[1]["text"]["type"], "plain_text")
        self.assertIn("• 직접 쓴 답변을 수정할 수 있습니다.\n• 여러 항목", blocks[1]["text"]["text"])
        self.assertNotIn("unrelated", str(payload))
        self.assertNotIn("출시 완료", str(payload))
        self.assertIn(f"commit/{SHA}", blocks[-1]["elements"][0]["text"])
        self.assertEqual(monitor.call_args.kwargs["thread_ts"], "123.42")

    def test_manual_update_is_plain_text_and_never_executed(self):
        os.environ["RELEASE_NOTES_KO"] = "- 항목 A\n- 항목 A\n• <!channel> <@U123>\n1. 검색 개선"
        os.environ["PREVIEW_ONLY"] = "true"
        self.assertEqual(ios.main(), 0)
        self.source_file.assert_not_called()
        text = self.report.call_args.args[0]["attachments"][0]["blocks"][1]["text"]
        self.assertEqual(text["type"], "plain_text")
        self.assertEqual(text["text"].count("항목 A"), 1)
        self.assertNotIn("<!channel>", self.report.call_args.args[0]["text"])
        self.assertLessEqual(len(ios.bullets("a" * 4000)), 1800)
        self.post_slack.assert_not_called()
        self.post_webhook.assert_not_called()

    def test_no_stale_release_notes_on_version_mismatch_or_unavailable_source(self):
        for failure in [["MARKETING_VERSION = 1.3.1;"], OSError("unavailable"),
                        ["MARKETING_VERSION = 1.3.2;", "{}"], ["MARKETING_VERSION = 1.3.2;", "bad"]]:
            self.source_file.side_effect = failure
            self.assertIn("변경 코드", ios.planned_notes("1.3.2", SHA))

    def test_planned_webhook_fallback_has_the_same_summary(self):
        del os.environ["DEPLOY_SLACK_BOT_TOKEN"]
        os.environ["DEPLOY_SLACK_WEBHOOK_URL"] = "unused"
        self.assertEqual(ios.main(), 0)
        payload = self.post_webhook.call_args.args[1]
        self.assertNotIn("channel", payload)
        self.assertIn("직접 쓴 답변", str(payload))

    def test_untrusted_inputs_stop_before_fetch_and_send(self):
        for key, value in [("SOURCE_SHA", "../main"), ("SOURCE_RUN_ID", "123?query"),
                           ("SOURCE_REPOSITORY", "wrong/repo"), ("RELEASE_VERSION", "1.3.2/.."),
                           ("RELEASE_PHASE", "other"), ("RELEASE_BUILD_NUMBER", "x")]:
            with patch.dict(os.environ, {key: value}), self.assertRaises(RuntimeError):
                ios.main()
        self.request_json.assert_not_called()
        self.source_file.assert_not_called()
        self.post_slack.assert_not_called()

    def test_progress_keeps_one_thread_and_does_not_claim_store_release(self):
        jobs = [{"name": "Build Signed iOS IPA", "conclusion": "success"},
                {"name": "Upload iOS IPA to TestFlight", "conclusion": "success"}]
        with patch.object(ios, "workflow_jobs", return_value=jobs):
            self.assertEqual(ios.main(), 0)
        replies = [entry.args[1] for entry in self.post_slack.call_args_list[1:]]
        self.assertEqual(len(replies), 2)
        self.assertTrue(all(p["thread_ts"] == "123.42" for p in replies))
        self.assertIn("TestFlight 접수 완료", replies[-1]["text"])
        self.assertNotIn("출시 완료", str(replies))

    def test_public_requires_exact_storefront_and_released_date(self):
        for attrs in [{"trackId": 1}, {"bundleId": "other"}, {"version": "1.3.1"},
                      {"currentVersionReleaseDate": "2099-01-01T00:00:00Z"}, {"releaseNotes": "  "}]:
            self.request_json.return_value = {"results": [{**STORE, **attrs}]}
            with self.assertRaises(RuntimeError):
                ios.public_release("1.3.2")
        self.post_slack.assert_not_called()

    def test_default_public_preview_does_not_require_slack_or_write_history(self):
        os.environ["RELEASE_PHASE"] = "released"
        del os.environ["GH_TOKEN"], os.environ["DEPLOY_SLACK_BOT_TOKEN"]
        self.request_json.side_effect = [{"results": [STORE]}, RUN]
        self.assertEqual(ios.main(), 0)
        msg = str(self.report.call_args.args[0])
        self.assertIn("2026-01-05 05:36 KST", msg)
        self.assertIn("App Store 출시 완료", msg)
        self.assertIn(ios.STORE_URL, msg)
        self.assertEqual(self.request_json.call_count, 2)
        self.post_slack.assert_not_called()
        self.post_webhook.assert_not_called()

    def test_wrong_build_or_wrong_run_not_published(self):
        os.environ["RELEASE_PHASE"] = "released"
        for field, value in [("run_number", 128), ("head_sha", "b"*40), ("path", "fake"), ("status", "queued")]:
            self.request_json.side_effect = [{"results": [STORE]}, {**RUN, field: value}]
            with self.assertRaises(RuntimeError):
                ios.main()
        self.post_slack.assert_not_called()

    def test_reserve_before_sending_then_commit_receipt_and_ignore_repeat(self):
        os.environ.update(RELEASE_PHASE="released", PREVIEW_ONLY="false")
        saved = []
        def api(url, **kwargs):
            if "itunes.apple.com" in url:
                return {"results": [STORE]}
            if "actions/runs" in url:
                return RUN
            if kwargs.get("method") == "PUT":
                body = kwargs["payload"]
                record = json.loads(base64.b64decode(body["content"]))
                self.assertEqual(body["branch"], "ios-release-history")
                self.assertEqual(self.post_slack.call_count, len(saved))
                if saved:
                    self.assertEqual(body["sha"], "reservation")
                else:
                    self.assertNotIn("sha", body)
                saved.append(record)
                return {"content": {"sha": "reservation"}}
            if not saved:
                raise urllib.error.HTTPError(url, 404, "new", None, None)
            return {"content": base64.b64encode(json.dumps(saved[-1]).encode()).decode()}
        self.request_json.side_effect = api
        self.assertEqual(ios.main(), 0)
        self.assertEqual(ios.main(), 0)
        self.assertEqual([r["delivery"] for r in saved], ["reserved", "sent"])
        self.assertEqual(saved[-1]["message_ts"], "123.42")
        self.assertEqual(saved[-1]["source_sha"], SHA)
        self.post_slack.assert_called_once()

    def test_uncertain_send_and_concurrent_reservations_do_not_repost(self):
        os.environ.update(RELEASE_PHASE="released", PREVIEW_ONLY="false")
        pending = {"delivery": "reserved", "version": "1.3.2"}
        self.request_json.return_value = {"content": base64.b64encode(json.dumps(pending).encode())}
        with self.assertRaisesRegex(RuntimeError, "Unresolved"):
            ios.main()
        self.request_json.side_effect = [
            urllib.error.HTTPError("url", 404, "missing", None, None), {"results": [STORE]}, RUN,
            urllib.error.HTTPError("url", 422, "exists", None, None),
        ]
        with self.assertRaises(urllib.error.HTTPError):
            ios.main()
        self.post_slack.assert_not_called()

    def test_slack_timeout_never_retries_through_webhook(self):
        os.environ.update(RELEASE_PHASE="released", PREVIEW_ONLY="false", DEPLOY_SLACK_WEBHOOK_URL="unused")
        self.request_json.side_effect = [
            urllib.error.HTTPError("url", 404, "missing", None, None), {"results": [STORE]}, RUN,
            {"content": {"sha": "reservation"}},
        ]
        self.post_slack.side_effect = TimeoutError()
        with self.assertRaises(TimeoutError):
            ios.main()
        self.post_slack.assert_called_once()
        self.post_webhook.assert_not_called()
        self.assertEqual(self.request_json.call_count, 4)


if __name__ == "__main__":
    unittest.main()
