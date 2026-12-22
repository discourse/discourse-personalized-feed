# frozen_string_literal: true

module PersonalizedFeed
  module Feed
    class Preferences
      PER_PAGE = 20
      SEARCH_LIMIT = 5

      # Use the indexed title field only. Existing choices stay under
      # "Your choices" so adding an interest cannot undo a previous exclusion.
      def self.search(user, term)
        query = Search.ts_query(term: Search.prepare_data(term, :topic), weight_filter: "A")
        choices = Feedback.where(user:).select(:topic_id)
        TopicActivity.with_timeout do
          TopicQuery
            .new(user)
            .personalized_eligible_topics
            .joins(:topic_search_data)
            .where("topic_search_data.search_data @@ #{query}")
            .where.not(topics: { id: choices })
            .where.not(categories: { search_priority: Searchable::PRIORITIES[:ignore] })
            .reorder(Arel.sql("#{TopicActivity::SQL} DESC, topics.id DESC"))
            .distinct
            .limit(SEARCH_LIMIT)
            .pluck("topics.id", "topics.title", Arel.sql(TopicActivity::SQL))
            .map { |id, title, _activity| { id:, title: } }
        end
      end

      def self.call(user, offset: 0)
        seeds = Activity::Seeds.call(user).pluck(:topic_id)
        visible =
          TopicScope.without_ignored_authors(TopicScope.eligible.secured(user.guardian), user)
        titles = visible.where(id: seeds).pluck(:id, :title).to_h
        choices =
          Feedback
            .where(user:, topic_id: visible.select(:id))
            .where("dismissed OR excluded_seed OR affinity <> 0")
            .joins(:topic)
            .order(updated_at: :desc, id: :desc)
            .offset(offset)
            .limit(PER_PAGE + 1)
            .pluck(:topic_id, "topics.title", :affinity, :dismissed, :excluded_seed)
        {
          seeds: seeds.filter_map { |id| { id:, title: titles[id] } if titles.key?(id) },
          choices:
            choices
              .first(PER_PAGE)
              .map do |id, title, affinity, dismissed, excluded|
                { id:, title:, affinity:, dismissed:, excluded: }
              end,
          per_page: PER_PAGE,
          more_choices: choices.size > PER_PAGE,
        }
      end
    end
  end
end
