# frozen_string_literal: true

# name: discourse-personalized-feed
# about: A transparent personalized topic feed driven by user activity and administrator-approved interests
# version: 0.1.0
# authors: Discourse
# url: https://github.com/discourse/discourse-personalized-feed
# required_version: 3.5.0

enabled_site_setting :personalized_feed_enabled

module ::PersonalizedFeed
  PLUGIN_NAME = "discourse-personalized-feed"
  OPTED_OUT_FIELD = "personalized_feed_opted_out"

  def self.enabled_for?(user)
    return false if !SiteSetting.personalized_feed_enabled
    return false if !user
    user.in_any_groups?(SiteSetting.personalized_feed_allowed_groups_map)
  end

  def self.opted_out?(user)
    return false if !user
    !!user.custom_fields[OPTED_OUT_FIELD]
  end

  def self.opted_out_user_ids
    UserCustomField.where(name: OPTED_OUT_FIELD, value: "t").select(:user_id)
  end
end

require_relative "lib/personalized_feed/engine"

register_asset "stylesheets/common/personalized-feed.scss"
register_svg_icon "wand-magic-sparkles"
register_svg_icon "bullhorn"

after_initialize do
  add_admin_route(
    "personalized_feed.admin.title",
    "discourse-personalized-feed",
    use_new_show_route: true,
  )

  register_user_custom_field_type(PersonalizedFeed::OPTED_OUT_FIELD, :boolean)

  reloadable_patch do
    Topic.prepend(PersonalizedFeed::TopicExtension)
    TopicQuery.prepend(PersonalizedFeed::TopicQueryExtension)
    ListController.prepend(PersonalizedFeed::ListControllerExtension)
  end

  add_to_serializer(
    :topic_list_item,
    :personalized_reasons,
    include_condition: -> { object.personalized_reasons.present? },
  ) { object.personalized_reasons }

  add_to_serializer(:current_user, :can_use_personalized_feed) do
    PersonalizedFeed.enabled_for?(object)
  end

  on(:user_destroyed) do |user|
    PersonalizedFeed::UserInterest.where(user_id: user.id).delete_all
    PersonalizedFeed::UserInterestOverride.where(user_id: user.id).delete_all
    PersonalizedFeed::Impression.where(user_id: user.id).delete_all
  end
end
