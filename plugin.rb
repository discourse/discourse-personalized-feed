# frozen_string_literal: true

# name: discourse-personalized-feed
# about: A transparent personalized topic feed driven by user activity and predefined interests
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

after_initialize {}
