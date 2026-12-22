# frozen_string_literal: true

module PersonalizedFeed
  class DailyMetric < ActiveRecord::Base
    self.table_name = "personalized_feed_daily_metrics"
  end
end

# == Schema Information
#
# Table name: personalized_feed_daily_metrics
#
#  id                                :bigint           not null, primary key
#  archive_preparations              :bigint           default(0), not null
#  collaborative_eligible_visits     :bigint           default(0), not null
#  collaborative_empty_visits        :bigint           default(0), not null
#  collaborative_exposed             :bigint           default(0), not null
#  collaborative_first_page_topics   :bigint           default(0), not null
#  collaborative_opened              :bigint           default(0), not null
#  collaborative_personalized_topics :bigint           default(0), not null
#  collaborative_preparations        :bigint           default(0), not null
#  collaborative_visits              :bigint           default(0), not null
#  day                               :date             not null
#  diagnostics                       :jsonb            not null
#  diagnostics_checkpoint            :jsonb            not null
#  eligible_personalized_visits      :bigint           default(0), not null
#  exposed                           :bigint           default(0), not null
#  first_page_archive_topics         :bigint           default(0), not null
#  first_page_mid_age_topics         :bigint           default(0), not null
#  first_page_older_topics           :bigint           default(0), not null
#  first_page_recent_topics          :bigint           default(0), not null
#  first_page_topics                 :bigint           default(0), not null
#  freshness_measured_visits         :bigint           default(0), not null
#  last_flushed_at                   :datetime
#  measured_visits                   :bigint           default(0), not null
#  opened                            :bigint           default(0), not null
#  personalized_first_page_topics    :bigint           default(0), not null
#  preparations                      :bigint           default(0), not null
#  redis_checkpoint                  :jsonb            not null
#  redis_generation                  :string           default(""), not null
#  semantic_eligible_visits          :bigint           default(0), not null
#  semantic_empty_visits             :bigint           default(0), not null
#  semantic_exposed                  :bigint           default(0), not null
#  semantic_first_page_topics        :bigint           default(0), not null
#  semantic_opened                   :bigint           default(0), not null
#  semantic_personalized_topics      :bigint           default(0), not null
#  semantic_preparations             :bigint           default(0), not null
#  semantic_visits                   :bigint           default(0), not null
#  served                            :bigint           default(0), not null
#  sessions                          :bigint           default(0), not null
#  created_at                        :datetime         not null
#  updated_at                        :datetime         not null
#
# Indexes
#
#  index_personalized_feed_daily_metrics_on_day  (day) UNIQUE
#
