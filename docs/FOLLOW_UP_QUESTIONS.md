# Follow-up learning — iOS 1.3.0

## Product flow

The study room supports two complementary ways to extend learning:

- **Get a follow-up:** the tutor asks one short question grounded in the
  learner's original answer, feedback, topic, and earlier turns. It targets a
  misconception, asks for missing reasoning, or applies an understood concept
  to a new situation. The learner answers and receives normal grading feedback.
- **Create a custom question:** the learner writes a study question and their
  own answer, then explicitly saves both as a personal study record. Public
  feed cards display **사용자 생성 질문 / User-created question / ユーザー作成の問題**
  in the score and difficulty position. There is no AI generation, grading,
  or synthetic zero score.

Both actions are explicit. Receiving a scheduled question or a push never
starts either action or replaces an active answer/composer draft. Existing
question and answer content remains available above the continuation. Leaving
and reopening the record restores accepted work and stored drafts.

## Boundaries

- A learning thread contains the original question and at most two generated
  follow-up questions. Only its latest graded question may generate the next
  follow-up; one generation may be active at a time.
- Skipping a follow-up ends that continuation. The skipped question remains
  visible as read-only thread context and occupies its original slot; reopening
  or deleting a question does not permit a branch or reset the two-question cap.
- Each generated follow-up consumes one question from the existing monthly
  allowance. The action explains this before submission. Quota reservation,
  completion, failure compensation, and request replay use the normal durable
  generation lifecycle; retries cannot charge twice.
- Custom questions do not consume the question generation allowance. Both
  question and answer are required to save. The resulting record is complete,
  not an unanswered question waiting for AI grading, and is accessible through
  the existing paginated record list and detail flow.
- Follow-ups stay private even when the original question is public. Custom
  questions use the account's default visibility and can be made public or private.
- Original scores are immutable. Follow-up grades are visible as additional
  practice, but excluded from independent topic ability and growth estimates,
  including client-side fallback calculations. Custom questions have no score
  and are also excluded from ability/growth estimates.
- Thread and custom-record access require ownership, including when an original
  question is public. Deletion and account changes must not expose stale
  content from another user.
- Korean, English, and Japanese labels follow the existing app localization
  mechanisms. Markdown remains supported in generated content.

## Backend contract

Question generation and grading remain backend-owned. Generated follow-ups
reuse the existing asynchronous generation Saga and grading lifecycle.
Records add parent/root record identity, follow-up depth, and question source;
legacy records decode as original questions with no parent.

- `POST /api/v1/records/{recordId}/follow-ups` accepts an `Idempotency-Key` and
  returns the existing accepted generation process. Its normal polling API is
  unchanged.
- `GET /api/v1/records/{recordId}/thread` returns the original and up to two
  follow-up records in conversation order.
- `POST /api/v1/studies/{topicId}/custom-questions` accepts question, answer,
  language, and an `Idempotency-Key`, and returns the saved record. This uses
  existing record persistence without calling OpenAI or reserving question
  allowance. The custom source distinguishes completed ungraded records from
  ordinary pending questions.

The iOS client polls only while the relevant screen is visible. The backend
continues accepted work independently of screen navigation. Submission
idempotency and drafts survive an uncertain response or app restart.

## Verification acceptance

- Generate the first and second follow-up from a graded original, then reject
  a third and reject branching from an earlier turn.
- Skip a follow-up, reopen the thread as read-only, and reject continuing from
  either the skipped turn or an earlier turn.
- Confirm that parent context reaches generation and that the generated record
  is private, linked to the same topic, and excluded from ability/growth data.
- Replay and race requests, including from two devices; verify one accepted
  question, one quota reservation, and exactly-once failure compensation.
- Save a custom question and answer, reopen the record, and verify there is
  no numeric grade or pending state. Confirm there are no OpenAI calls, quota
  changes, or ability/growth samples.
- Launch the iOS debug fixture `BUDDYSTUDY_SCREENSHOT_FIXTURE=mixed-feed`.
  Compare adjacent learner-authored and graded cards in All Studies. Their
  metadata rows should share a height at default text size, with reactions
  aligned on the right. Check that the label fits at accessibility sizes.
  Compare each horizontal divider with the one below the scope controls.
  They should line up at both ends and use the same color and pixel height.
  Confirm that the compact layout preserves the 44-point More button.
- Preserve unsaved custom drafts and idempotency on network failure and app
  restart; a retried save must not create a second record.
- Reject other users' record/thread/custom-question reads and writes.
- Navigate away and reopen, deliver a scheduled question, and switch accounts;
  preserve the correct user's drafts without displaying another user's thread.
- Run focused backend and iOS tests, the required generic iOS build, and
  physical iPhone verification. Record unavailable verification explicitly.

## Advertising status

The integrated release preserves the advertising configuration from the current
production branch: non-personalized AdMob native ads with the existing
BuddyStudy/Coupang fallback for eligible free feeds. Paid membership remains
ad-free. The earlier isolated implementation had removed AdMob; that unrelated
removal is not part of this production integration.
