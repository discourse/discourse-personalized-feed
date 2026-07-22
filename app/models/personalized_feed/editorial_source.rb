# frozen_string_literal: true

module PersonalizedFeed
  class EditorialSource < ActiveRecord::Base
    self.table_name = "personalized_feed_editorial_sources"

    enum :kind, { staff: 0, group: 1 }, prefix: true

    belongs_to :group, optional: true
    has_many :topic_candidates,
             class_name: "PersonalizedFeed::EditorialSourceTopicCandidate",
             dependent: :delete_all

    validates :name, :kind, presence: true
    validates :name, length: { maximum: 100 }
    validates :weight, inclusion: { in: 0..100 }
    validates :group, presence: true, if: :kind_group?
    validates :kind, uniqueness: { scope: :group_id }

    scope :available, -> { where(enabled: true) }
  end
end
