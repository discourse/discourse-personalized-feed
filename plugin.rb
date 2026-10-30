# frozen_string_literal: true
# name: discourse-personalized-feed
# about: A native topic feed using local reading activity, shared likes, and topic embeddings
# version: 0.2.0
# authors: Discourse
# url: https://github.com/discourse/discourse-personalized-feed
# required_version: 2026.6.0-latest

enabled_site_setting :personalized_feed_enabled
module ::PersonalizedFeed
  PLUGIN_NAME = "discourse-personalized-feed"
  OPTED_OUT_FIELD = "personalized_feed_opted_out"
  def self.enabled_for?(user)
    SiteSetting.personalized_feed_enabled && user &&
      user.in_any_groups?(SiteSetting.personalized_feed_allowed_groups_map)
  end

  def self.opted_out?(user)
    !!user&.custom_fields&.[](OPTED_OUT_FIELD)
  end
end
require_relative "lib/personalized_feed/engine"
register_asset "stylesheets/common/personalized-feed.scss"
register_svg_icon "wand-magic-sparkles"

# Cleanup must also run while the plugin is disabled.
# rubocop:disable Discourse/Plugins/UsePluginInstanceOn
DiscourseEvent.on(:user_destroyed) do |user|
  PersonalizedFeed::Feedback.where(user_id: user.id).delete_all
  PersonalizedFeed::UserState.where(user_id: user.id).delete_all
  PersonalizedFeed::State.clear(user.id)
end
# rubocop:enable Discourse/Plugins/UsePluginInstanceOn

# Native topic-list mode; homepage placement is optional, on core versions
# exposing the homepage registry. The canonical URL always remains available.
if respond_to?(:register_homepage)
  register_homepage(
    "personalized",
    name: "personalized_feed.title",
    path: "/personalized",
    route: "list#personalized",
    anonymous: false,
  )
end

after_initialize do
  on(:user_seen) do |user|
    PersonalizedFeed::Feed::Scheduler.request(user, warm: true)
  rescue StandardError => error
    Discourse.warn_exception(error, message: "Personalized feed: warming request failed")
  end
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
    PostTiming.singleton_class.prepend(PersonalizedFeed::PostTimingExtension)
  end
  add_to_serializer(
    :topic_list_item,
    :personalized_reasons,
    include_condition: -> { object.personalized_reasons.present? },
  ) { object.personalized_reasons }
  add_to_serializer(
    :topic_list_item,
    :personalized_snapshot,
    include_condition: -> { object.personalized_snapshot.present? },
  ) { object.personalized_snapshot }
  add_to_serializer(:current_user, :can_use_personalized_feed) do
    !!PersonalizedFeed.enabled_for?(object)
  end
end
