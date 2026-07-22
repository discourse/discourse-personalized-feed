# frozen_string_literal: true

module PersonalizedFeed
  class Interest < ActiveRecord::Base
    self.table_name = "personalized_feed_interests"

    enum :status, { active: 0, paused: 1 }

    has_many :terms, class_name: "PersonalizedFeed::InterestTerm", dependent: :delete_all
    has_many :user_interests, dependent: :delete_all
    has_many :user_interest_overrides, dependent: :delete_all
    has_many :topic_candidates, dependent: :delete_all

    validates :name, :slug, :status, presence: true
    validates :name, :query, length: { maximum: 100 }
    validates :slug, uniqueness: true
    validates :slug, format: { with: /\A[a-z0-9]+(?:-[a-z0-9]+)*\z/ }
    scope :available, -> { active }

    def search_text
      query.presence || name
    end

    def search_texts
      [search_text, *terms.pluck(:query)].compact_blank.uniq
    end
  end
end

# == Schema Information
#
# Table name: personalized_feed_interests
#
#  id            :bigint           not null, primary key
#  approved_at   :datetime
#  name          :string           not null
#  query         :string           default(""), not null
#  slug          :string           not null
#  status        :integer          default("active"), not null
#  created_at    :datetime         not null
#  updated_at    :datetime         not null
#  created_by_id :integer
#
# Indexes
#
#  index_personalized_feed_interests_on_slug  (slug) UNIQUE
#
