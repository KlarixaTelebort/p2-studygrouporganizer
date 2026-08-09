-- ============================================================================
-- STUDY GROUP PLATFORM: ADVANCED ENGAGEMENT & PERFORMANCE ANALYTICS
-- Target Domain: EdTech / Collaborative Learning Systems
-- Objectives:
--   1. Track student study group participation & session attendance.
--   2. Calculate student quiz mastery scores within specific study groups.
--   3. Compute group activity recency, frequency, and duration metrics.
--   4. Segment study groups by engagement tier (High-Performing, At Risk, Churned).
--   5. Derive cumulative time spent in study sessions across cohorts.
-- ============================================================================

WITH RECURSIVE study_date_range AS (
    -- CTE 1: Generate date spine for temporal cohort alignment
    SELECT CAST('2026-01-01' AS DATE) AS activity_date
    UNION ALL
    SELECT DATEADD(day, 1, activity_date)
    FROM study_date_range
    WHERE activity_date < CAST('2026-08-01' AS DATE)
),

raw_group_activity AS (
    -- CTE 2: Aggregate raw study session metrics per group and member
    SELECT 
        sg.group_id,
        sg.group_name,
        sg.subject_code,
        sg.created_at AS group_creation_date,
        gm.student_id,
        gm.role AS member_role,
        gm.joined_at AS member_joined_date,
        COUNT(DISTINCT ss.session_id) AS total_sessions_attended,
        SUM(DATEDIFF(minute, ss.start_time, ss.end_time)) AS total_study_minutes,
        MAX(ss.start_time) AS last_active_session_timestamp,
        DATEDIFF(day, MAX(ss.start_time), CURRENT_TIMESTAMP) AS days_since_last_session
    FROM study_groups sg
    INNER JOIN group_memberships gm 
        ON sg.group_id = gm.group_id
    LEFT JOIN session_attendance sa 
        ON gm.student_id = sa.student_id
    LEFT JOIN study_sessions ss 
        ON sa.session_id = ss.session_id 
       AND ss.group_id = sg.group_id
    WHERE sg.is_active = TRUE
      AND gm.status = 'ACTIVE'
    GROUP BY 
        sg.group_id,
        sg.group_name,
        sg.subject_code,
        sg.created_at,
        gm.student_id,
        gm.role,
        gm.joined_at
),

quiz_performance_summary AS (
    -- CTE 3: Calculate average quiz performance within study groups
    SELECT 
        q.group_id,
        qr.student_id,
        COUNT(DISTINCT q.quiz_id) AS total_quizzes_taken,
        ROUND(AVG(qr.score_percentage), 2) AS avg_quiz_score,
        SUM(CASE WHEN qr.score_percentage >= 80.0 THEN 1 ELSE 0 END) AS quizzes_passed
    FROM group_quizzes q
    INNER JOIN quiz_results qr 
        ON q.quiz_id = qr.quiz_id
    WHERE q.published_at IS NOT NULL
    GROUP BY 
        q.group_id, 
        qr.student_id
),

student_combined_metrics AS (
    -- CTE 4: Combine group activity with quiz performance metrics
    SELECT 
        rga.group_id,
        rga.group_name,
        rga.subject_code,
        rga.student_id,
        rga.member_role,
        rga.total_sessions_attended,
        COALESCE(rga.total_study_minutes, 0) AS total_study_minutes,
        rga.days_since_last_session,
        COALESCE(qps.total_quizzes_taken, 0) AS total_quizzes_taken,
        COALESCE(qps.avg_quiz_score, 0.0) AS avg_quiz_score,
        COALESCE(qps.quizzes_passed, 0) AS quizzes_passed
    FROM raw_group_activity rga
    LEFT JOIN quiz_performance_summary qps 
        ON rga.group_id = qps.group_id 
       AND rga.student_id = qps.student_id
),

group_level_aggregates AS (
    -- CTE 5: Aggregate metrics to the study group level and rank performance
    SELECT 
        group_id,
        group_name,
        subject_code,
        COUNT(DISTINCT student_id) AS total_members,
        SUM(total_sessions_attended) AS group_total_sessions,
        SUM(total_study_minutes) AS group_total_study_minutes,
        ROUND(AVG(avg_quiz_score), 2) AS group_avg_quiz_score,
        MIN(days_since_last_session) AS group_days_inactive,
        -- Apply NTILE window functions for relative group segmentation scoring
        NTILE(4) OVER (ORDER BY SUM(total_study_minutes) ASC) AS duration_quartile,
        NTILE(4) OVER (ORDER BY MIN(days_since_last_session) DESC) AS recency_quartile,
        NTILE(4) OVER (ORDER BY AVG(avg_quiz_score) ASC) AS performance_quartile
    FROM student_combined_metrics
    GROUP BY 
        group_id,
        group_name,
        subject_code
),

study_group_segmentation AS (
    -- CTE 6: Assign functional operational tiers to study groups
    SELECT 
        group_id,
        group_name,
        subject_code,
        total_members,
        group_total_sessions,
        group_total_study_minutes,
        group_avg_quiz_score,
        group_days_inactive,
        (duration_quartile + recency_quartile + performance_quartile) AS composite_engagement_score,
        CASE 
            WHEN duration_quartile >= 3 AND performance_quartile >= 3 AND group_days_inactive <= 7 
                THEN 'High Performing & Active'
            WHEN duration_quartile >= 2 AND group_days_inactive <= 14 
                THEN 'Consistent Study Group'
            WHEN group_days_inactive BETWEEN 15 AND 30 
                THEN 'Needs Re-engagement'
            WHEN group_days_inactive > 30 
                THEN 'Dormant / Inactive Group'
            ELSE 'Moderate Activity'
        END AS group_health_status
    FROM group_level_aggregates
)

-- Final Query Output: Cohort engagement summary with running window calculations
SELECT 
    sgs.subject_code,
    sgs.group_health_status,
    COUNT(sgs.group_id) AS total_study_groups,
    SUM(sgs.total_members) AS total_participating_students,
    ROUND(AVG(sgs.group_total_study_minutes / NULLIF(sgs.total_members, 0)), 1) AS avg_minutes_per_student,
    ROUND(AVG(sgs.group_avg_quiz_score), 2) AS cohort_avg_quiz_score,
    -- Running total of study minutes across health statuses within each academic subject
    SUM(SUM(sgs.group_total_study_minutes)) OVER (
        PARTITION BY sgs.subject_code 
        ORDER BY SUM(sgs.group_total_study_minutes) DESC
        ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW
    ) AS cumulative_subject_study_minutes,
    -- Rank groups within subject area based on overall engagement
    DENSE_RANK() OVER (
        PARTITION BY sgs.subject_code 
        ORDER BY AVG(sgs.composite_engagement_score) DESC
    ) AS subject_engagement_rank
FROM study_group_segmentation sgs
GROUP BY 
    sgs.subject_code,
    sgs.group_health_status
HAVING 
    COUNT(sgs.group_id) > 0
ORDER BY 
    sgs.subject_code ASC,
    total_study_groups DESC;
