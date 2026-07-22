# frozen_string_literal: true

module PersonalizedFeed
  class Interest < ActiveRecord::Base
    self.table_name = "personalized_feed_interests"

    enum :kind, { semantic: 0, staff: 1, group: 2 }, prefix: true

    has_many :user_interests, dependent: :delete_all
    has_many :user_interest_overrides, dependent: :delete_all
    has_many :topic_candidates, dependent: :delete_all

    validates :name, :slug, :kind, presence: true
    validates :slug, uniqueness: true
    validates :slug, format: { with: /\A[a-z0-9]+(?:-[a-z0-9]+)*\z/ }
    validates :role_key, presence: true, if: :kind_group?

    scope :available, -> { where(enabled: true) }

    def search_text
      query.presence || name
    end
  end
end

# == Schema Information
#
# Table name: personalized_feed_interests
#
#  id         :bigint           not null, primary key
#  enabled    :boolean          default(TRUE), not null
#  kind       :integer          default("semantic"), not null
#  name       :string           not null
#  query      :string           default(""), not null
#  role_key   :string           default(""), not null
#  slug       :string           not null
#  created_at :datetime         not null
#  updated_at :datetime         not null
#
# Indexes
#
#  index_personalized_feed_interests_on_slug  (slug) UNIQUE
#
