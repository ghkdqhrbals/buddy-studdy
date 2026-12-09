alter table users add column custom_questions_public_by_default boolean not null default true;
alter table questions drop constraint chk_custom_question_no_grade;
alter table questions add constraint chk_custom_question_no_grade check (
    source <> 'custom_question' or
    (status = 'graded' and score is null and is_correct is null and grading_status is null
     and grading_request_id is null and answer is not null)
);
