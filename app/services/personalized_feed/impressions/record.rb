# frozen_string_literal: true

module PersonalizedFeed
  module Impressions
    class Record
      def self.call(user:, topics:, offset: 0)
        return 0 if topics.blank?

        now = Time.current
        rows =
          topics.each_with_index.map do |topic, index|
            { user_id: user.id, topic_id: topic.id, position: offset + index, created_at: now }
          end

        Impression.insert_all!(rows)
        rows.length
      end
    end
  end
end
