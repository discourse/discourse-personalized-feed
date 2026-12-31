# frozen_string_literal: true

module PersonalizedFeed
  module Feed
    # All expensive scans run once per site in a background job. The per-topic
    # limit keeps an exceptionally long thread from dominating the work.
    class DiscussionActivity
      REPLY_LIMIT = 1_500
      # Near-ubiquitous accounts offer little discrimination and can generate
      # a quadratic number of pairs in the self-join.
      MAX_DISCUSSIONS = 256
      MIN_SUPPORT = 2
      AUDIENCE_PRIOR = 10

      def initialize
        @now = Time.current
        @topics =
          TopicActivity
            .in_band(TopicScope.eligible, 0, 30)
            .order(Arel.sql("#{TopicActivity::SQL} DESC, topics.id DESC"))
            .limit(Momentum::BACKGROUND)
            .pluck("topics.id", Arel.sql(TopicActivity::SQL), "topics.created_at")
        @active = @topics.first(Momentum::POOL)
      end

      attr_reader :now

      def background_ids
        @topics.map(&:first)
      end

      def activity
        return {} if @active.empty?
        rows = DB.query(<<~SQL, **reply_params(@active, 7.days))
          WITH replies AS MATERIALIZED (#{replies_sql}),
          people AS (
            SELECT topic_id, user_id, MIN(hours) AS latest, MAX(hours) AS first,
                   SUM(EXP(-hours)) FILTER (WHERE hours <= 24) AS volume
            FROM replies
            GROUP BY topic_id, user_id
          )
          SELECT topic_id, COUNT(*) AS breadth, COUNT(*) FILTER (WHERE latest <= 1) AS recent,
                 SUM(EXP(-latest * 4)) FILTER (WHERE latest <= 24) AS people_15m,
                 SUM(EXP(-latest / 4)) FILTER (WHERE latest <= 24) AS people_4h,
                 SUM(volume) AS replies_1h,
                 SUM(EXP(-first * 4)) AS new_15m, SUM(EXP(-first)) AS new_1h,
                 SUM(EXP(-first / 4)) AS new_4h
          FROM people
          GROUP BY topic_id
        SQL
        counts = rows.index_by(&:topic_id)
        @active.to_h do |id, last_post, created|
          row = counts[id]
          score =
            Momentum.activity(
              since_post: [@now - last_post, 0].max,
              age: [@now - created, 0].max,
              people_15m: row&.people_15m.to_f,
              people_4h: row&.people_4h.to_f,
              replies_1h: row&.replies_1h.to_f,
              new_15m: row&.new_15m.to_f,
              new_1h: row&.new_1h.to_f,
              new_4h: row&.new_4h.to_f,
              breadth: row&.breadth.to_i,
            )
          [id, { score:, quiet: row&.recent.to_i.zero? }]
        end
      end

      # A reply contributes at most once per public topic. Account identifiers
      # stay inside this query. Neither the cache nor explanations contain them.
      def overlap
        params = reply_params(@topics, 30.days).merge(active: @active.map(&:first))
        DB.query(<<~SQL, **params)
          WITH edges AS MATERIALIZED (
            SELECT DISTINCT topic_id, user_id FROM (#{replies_sql}) replies
          ), audiences AS (
            SELECT topic_id, COUNT(*) + #{AUDIENCE_PRIOR} AS size FROM edges GROUP BY topic_id
          ), participants AS (
            SELECT user_id, 1.0 / SQRT(COUNT(*)) AS weight FROM edges GROUP BY user_id
            HAVING COUNT(*) <= #{MAX_DISCUSSIONS}
          ), common AS (
            SELECT seed.topic_id AS seed_id, active.topic_id, SUM(participants.weight) AS weight
            FROM edges active
            JOIN participants ON participants.user_id = active.user_id
            JOIN edges seed ON active.user_id = seed.user_id AND active.topic_id <> seed.topic_id
            WHERE active.topic_id IN (:active)
            GROUP BY seed.topic_id, active.topic_id
            HAVING COUNT(*) >= #{MIN_SUPPORT}
          )
          SELECT common.seed_id, common.topic_id,
                 common.weight / SQRT(seed.size * active.size) AS value
          FROM common
          JOIN audiences seed ON seed.topic_id = common.seed_id
          JOIN audiences active ON active.topic_id = common.topic_id
        SQL
      end

      # Center similarities against the full sample, including each valid diagonal.
      # Return one array per seed in activity order. Missing vectors and self
      # comparisons must leave a NULL in place so later columns stay aligned.
      def similarities
        model = Semantic::Neighbors.definition
        return [] if !model
        table = DiscourseAi::Embeddings::Schema.for(Topic, vector_def: model).table
        params = {
          model: model.id,
          version: model.version,
          strategy: model.strategy_id,
          revision: model.strategy_version,
          topics: background_ids,
          active: @active.map(&:first),
        }
        DB.query(<<~SQL, **params)
          WITH vectors AS MATERIALIZED (
            SELECT topic_id, l2_normalize(embeddings) AS unit
            FROM #{table}
            WHERE topic_id IN (:topics) AND model_id = :model AND model_version = :version
              AND strategy_id = :strategy AND strategy_version = :revision
              AND l2_norm(embeddings) > 0
          ), baseline AS (
            SELECT AVG(unit::vector) AS center FROM vectors
          ), active AS MATERIALIZED (
            SELECT topic_id, position, unit, (unit::vector <#> center) AS bias
            FROM unnest(ARRAY[:active]::integer[]) WITH ORDINALITY AS topics(topic_id, position)
            LEFT JOIN vectors USING (topic_id)
            CROSS JOIN baseline
          )
          SELECT seed.topic_id AS seed_id, ARRAY(
            SELECT CASE WHEN seed.topic_id <> active.topic_id
                        THEN active.bias - (seed.unit <#> active.unit) END
            FROM active ORDER BY active.position
          ) AS similarities
          FROM vectors seed
        SQL
      end

      private

      def reply_params(topics, window)
        { ids: topics.map(&:first), regular: Post.types[:regular], since: @now - window, now: @now }
      end

      def replies_sql
        <<~SQL
          SELECT ids.topic_id, post.user_id,
                 EXTRACT(EPOCH FROM (:now::timestamp - post.created_at))::float8 / 3600 AS hours
          FROM unnest(ARRAY[:ids]::integer[]) AS ids(topic_id)
          CROSS JOIN LATERAL (
            SELECT user_id, created_at FROM posts
            WHERE topic_id = ids.topic_id AND created_at >= :since AND created_at < :now
              AND deleted_at IS NULL AND NOT hidden AND post_type = :regular
              AND user_id > 0 AND post_number > 1
            ORDER BY created_at DESC, id DESC
            LIMIT #{REPLY_LIMIT}
          ) post
        SQL
      end
    end
  end
end
