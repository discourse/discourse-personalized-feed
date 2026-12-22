# frozen_string_literal: true

module Jobs
  class PersonalizedFeedAfterFeedback < ::Jobs::Base
    def execute(args)
      user = User.find_by(id: args[:user_id])
      return unless PersonalizedFeed.enabled_for?(user)
      return unless PersonalizedFeed::UserState.where(user:, preparation_needed: true).exists?
      PersonalizedFeed::Feed::Scheduler.request(user)
    end
  end
end
