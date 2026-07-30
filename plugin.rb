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
end
