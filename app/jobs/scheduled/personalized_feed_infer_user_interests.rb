# frozen_string_literal: true

module Jobs
  class PersonalizedFeedInferUserInterests < ::Jobs::Scheduled
    every 1.hour
    sidekiq_options queue: "low"
    cluster_concurrency 1

    def execute(args)
      return if !SiteSetting.personalized_feed_enabled

      scope =
        User
          .real
          .activated
          .not_suspended
          .where(staged: false)
          .where("last_seen_at >= ?", SiteSetting.personalized_feed_active_user_days.days.ago)
          .where.not(id: PersonalizedFeed.opted_out_user_ids)

      allowed_group_ids = SiteSetting.personalized_feed_allowed_groups_map
      if !allowed_group_ids.include?(Group::AUTO_GROUPS[:everyone])
        scope = scope.where(id: GroupUser.where(group_id: allowed_group_ids).select(:user_id))
      end

      scope.find_each(batch_size: 100) { |user| PersonalizedFeed::UserInterests::Infer.call(user) }
    end
  end
end
