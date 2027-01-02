# Aggregate only: actual public signup records, not all users created by imports/admin.
# Registration window is Asia/Shanghai calendar days including today; downstream events
# are cumulative after signup and strictly before as_of. No anonymous denominator.
class VideoAttributionReport
  DAYS = [7, 30, 90].freeze
  METRICS = %w[registrations verified_ai_users question_users paid_users first_paid_after_ai_users paid_after_ai_users cny_paid_users usd_paid_users].freeze
  Result = Struct.new(:rows, :totals, :excluded, :requested_start, :effective_start, :as_of,
                      :launch_at, :enabled, keyword_init: true)

  # Every intermediate row is one user, and only anonymous aggregate fields are returned.
  # Two lateral queries use existing user_id indexes; MergeLog checks use its source/target
  # indexes, deliberately never reading payload. Exclude merged accounts entirely because
  # UserMergeService rewrites usage_logs/orders.user_id and original ownership is ambiguous.
  SQL = <<~SQL.freeze
    WITH cohort AS (
      SELECT vr.user_id, u.created_at AS registered_at, vr.source, vr.medium, vr.campaign,
             (u.archived_at IS NOT NULL
               OR EXISTS (SELECT 1 FROM merge_logs m WHERE m.source_user_id = u.id)
               OR EXISTS (SELECT 1 FROM merge_logs m WHERE m.target_user_id = u.id)) AS excluded
      FROM video_registrations vr
      JOIN users u ON u.id = vr.user_id
      WHERE u.created_at >= :start_at AND u.created_at < :as_of
        AND vr.created_at < :as_of
    ),
    with_ai AS (
      SELECT c.*, a.first_ai_at, a.first_question_at
      FROM cohort c
      LEFT JOIN LATERAL (
        SELECT MIN(l.confirmed_at) AS first_ai_at,
               MIN(l.confirmed_at) FILTER (
                 WHERE l.tool_name IN ('holdle_ask', 'holdle_history_replay')
               ) AS first_question_at
        FROM usage_logs l
        WHERE l.user_id = c.user_id AND l.status IN ('confirmed','merged')
          AND l.tool_name IN ('holdle_get_rules','holdle_ask','holdle_history_replay')
          AND l.confirmed_at >= c.registered_at AND l.confirmed_at < :as_of
      ) a ON true
      WHERE NOT c.excluded
    ),
    with_paid AS (
      SELECT a.*, p.first_paid_at, p.paid_after_ai, p.cny_paid, p.usd_paid
      FROM with_ai a
      LEFT JOIN LATERAL (
        SELECT MIN(o.paid_at) AS first_paid_at,
               BOOL_OR(o.paid_at > a.first_ai_at) AS paid_after_ai,
               BOOL_OR(LOWER(o.currency) = 'cny') AS cny_paid,
               BOOL_OR(LOWER(o.currency) = 'usd') AS usd_paid
        FROM orders o
        WHERE o.user_id = a.user_id AND o.status = 'paid' AND o.amount_cents > 0
          AND o.paid_at >= a.registered_at AND o.paid_at < :as_of
      ) p ON true
    )
    SELECT source, medium, campaign,
           COUNT(*) AS registrations,
           COUNT(*) FILTER (WHERE first_ai_at IS NOT NULL) AS verified_ai_users,
           COUNT(*) FILTER (WHERE first_question_at IS NOT NULL) AS question_users,
           COUNT(*) FILTER (WHERE first_paid_at IS NOT NULL) AS paid_users,
           COUNT(*) FILTER (WHERE first_paid_at > first_ai_at) AS first_paid_after_ai_users,
           COUNT(*) FILTER (WHERE paid_after_ai) AS paid_after_ai_users,
           COUNT(*) FILTER (WHERE cny_paid) AS cny_paid_users,
           COUNT(*) FILTER (WHERE usd_paid) AS usd_paid_users,
           FALSE AS exclusion_total
    FROM with_paid
    GROUP BY source, medium, campaign
    UNION ALL
    SELECT NULL, NULL, NULL, COUNT(*), 0, 0, 0, 0, 0, 0, 0, TRUE
    FROM cohort WHERE excluded
  SQL

  def self.call(days: 7, now: Time.current)
    days = DAYS.include?(days) ? days : 7
    as_of = now.in_time_zone("Asia/Shanghai")
    requested_start = as_of.beginning_of_day - (days - 1).days
    launch_at = VideoAttribution.launch_at
    effective_start = [requested_start, launch_at].compact.max
    rows = []
    excluded = 0

    if effective_start < as_of
      # Only internally validated date values, no dynamic identifiers or SQL from user parameters.
      sql = ActiveRecord::Base.sanitize_sql_array([SQL, { start_at: effective_start, as_of: as_of }])
      ActiveRecord::Base.connection.select_all(sql).each do |row|
        if row.delete("exclusion_total")
          excluded = row.fetch("registrations").to_i
        else
          rows << row
        end
      end
    end

    rows.sort_by! { |row| [-row.fetch("registrations").to_i, row["source"].to_s, row["campaign"].to_s] }
    totals = METRICS.to_h { |metric| [metric, rows.sum { |row| row.fetch(metric).to_i }] }
    Result.new(rows: rows, totals: totals, excluded: excluded, requested_start: requested_start,
               effective_start: effective_start, as_of: as_of, launch_at: launch_at,
               enabled: VideoAttribution.enabled?(now: now))
  end
end
