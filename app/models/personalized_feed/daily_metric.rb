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
#  id                             :bigint           not null, primary key
#  day                            :date             not null
#  eligible_personalized_visits   :bigint           default(0), not null
#  exposed                        :bigint           default(0), not null
#  first_page_topics              :bigint           default(0), not null
#  last_flushed_at                :datetime
#  measured_visits                :bigint           default(0), not null
#  opened                         :bigint           default(0), not null
#  personalized_first_page_topics :bigint           default(0), not null
#  redis_checkpoint               :jsonb            not null
#  redis_generation               :string           default(""), not null
#  served                         :bigint           default(0), not null
#  sessions                       :bigint           default(0), not null
#  created_at                     :datetime         not null
#  updated_at                     :datetime         not null
#
# Indexes
#
#  index_personalized_feed_daily_metrics_on_day  (day) UNIQUE
#
