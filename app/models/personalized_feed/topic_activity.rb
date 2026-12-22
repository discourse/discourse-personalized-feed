# frozen_string_literal: true
module PersonalizedFeed
  class TopicActivity
    SQL = "COALESCE(topics.last_posted_at, topics.created_at)"
    WINDOWS = [7, 30, 90, 180, 365].freeze
    BANDS = [[0, 30], [30, 180], [180, 365]].freeze
    BUDGETS = [30, 20, 10].freeze
    AGE_COUNTERS = %i[
      first_page_recent_topics
      first_page_mid_age_topics
      first_page_older_topics
      first_page_archive_topics
    ].freeze

    def self.cache_key
      exclusions = [
        SiteSetting.personalized_feed_excluded_categories,
        SiteSetting.personalized_feed_excluded_tags,
      ]
      "pf:activity:v1:#{Digest::SHA256.hexdigest(exclusions.to_json)}"
    end

    def self.distribution
      Discourse
        .cache
        .fetch(cache_key, expires_in: 1.hour) do
          counts =
            with_timeout do
              columns =
                WINDOWS.map do |days|
                  cutoff = Topic.connection.quote(days.days.ago)
                  "COUNT(*) FILTER (WHERE #{SQL} >= #{cutoff})"
                end
              TopicScope.eligible.pick(
                *columns.map { |column| Arel.sql(column) },
                Arel.sql("COUNT(*)"),
              )
            end
          { counts: WINDOWS.zip(counts).to_h, total: counts.last, measured_at: Time.current.to_i }
        end
    rescue ActiveRecord::QueryCanceled
      unavailable = { counts: nil, total: nil, error: "timeout", measured_at: Time.current.to_i }
      Discourse.cache.write(cache_key, unavailable, expires_in: 5.minutes)
      unavailable
    end

    def self.budgets
      counts = distribution[:counts]
      return BUDGETS unless counts
      capacities = BANDS.map { |lower, upper| [counts[upper] - counts.fetch(lower, 0), 1].max }
      budgets = BUDGETS.zip(capacities).map { |budget, capacity| [budget, capacity].min }
      remaining = BUDGETS.sum - budgets.sum
      budgets.each_index do |index|
        added = [remaining, capacities[index] - budgets[index]].min
        budgets[index] += added
        remaining -= added
      end
      budgets
    end

    def self.in_band(scope, lower, upper)
      scope = scope.where("#{SQL} < ?", lower.days.ago) if lower.positive?
      scope = scope.where("#{SQL} >= ?", upper.days.ago) if upper
      scope
    end

    def self.age_days(last_posted_at, created_at)
      [(Time.current - (last_posted_at || created_at)) / 1.day, 0].max
    end

    def self.multiplier(age_days)
      # Preserve a full month's discovery window even on very busy communities.
      0.5**([age_days - 30, 0].max / 90.0)
    end

    def self.counter(last_posted_at)
      age = age_days(last_posted_at, nil)
      AGE_COUNTERS[[30, 180, 365].index { |days| age <= days } || 3]
    end

    # A newly published topic can still be awaiting its vector or its
    # first shared likes. Retry empty searches at the empty-pool interval.
    def self.cached_neighbors(key)
      result = Discourse.cache.read(key)
      return result if result
      result = with_timeout { yield }
      Discourse.cache.write(key, result, expires_in: result.fetch(:ids).empty? ? 5.minutes : 1.hour)
      result
    end

    def self.with_timeout
      ActiveRecord::Base.transaction(requires_new: true) do
        previous = DB.query_single("SHOW statement_timeout").first
        DB.exec "SET LOCAL statement_timeout = '2s'"
        result = yield
        DB.exec "SET LOCAL statement_timeout = ?", previous
        result
      end
    end
  end
end
