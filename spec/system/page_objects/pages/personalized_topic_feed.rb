# frozen_string_literal: true

module PageObjects
  module Pages
    class PersonalizedTopicFeed < PageObjects::Pages::Base
      def visit
        page.visit "/personalized"
      end

      def has_tuning_controls?
        page.has_css?(".personalized-feed-tune")
      end

      def has_no_tuning_controls?
        page.has_no_css?(".personalized-feed-tune")
      end

      # A card layout can nest multiple .topic-list-item elements per topic.
      # Count the one feed menu attached to each delivered recommendation.
      def has_recommendations?(count:)
        page.has_css?(".personalized-feed-list [data-pf-topic-id]", count:)
      end

      def scroll_to_last_recommendation
        page.scroll_to(all(".personalized-feed-list [data-pf-topic-id]").last, align: :top)
      end

      def open_options(topic)
        find("[data-pf-topic-id='#{topic.id}'] .personalized-feed-options").click
      end

      def has_reason?(title)
        page.has_css?(".personalized-feed-menu__reason", text: title)
      end

      def hide_topic
        find(".personalized-feed-dismiss").click
      end

      def tune
        find(".personalized-feed-tune").click
      end

      def has_expired_page?
        page.has_css?(
          ".personalized-feed-page-error",
          text: I18n.t("js.personalized_feed.page_expired"),
        )
      end

      def has_no_expired_page?
        page.has_no_css?(".personalized-feed-page-error")
      end

      def refresh_list
        find(".personalized-feed-page-error .btn").click
      end

      def has_start_button?
        page.has_css?(
          ".personalized-feed-preparation .empty-state__cta",
          text: I18n.t("js.personalized_feed.choose_topic"),
        )
      end

      def start
        find(".personalized-feed-preparation .empty-state__cta .btn").click
      end

      def search_interests(term)
        find(".personalized-feed-interests input").fill_in(with: term)
        find(".personalized-feed-interests__submit").click
      end

      def has_match?(topic)
        page.has_css?("[data-match-id='#{topic.id}']", text: topic.title)
      end

      def add_interest(topic)
        find("[data-match-id='#{topic.id}'] .personalized-feed-interests__add").click
      end

      def choose_preferences
        find(
          ".personalized-feed-preferences__views label",
          text: I18n.t("js.personalized_feed.choices"),
        ).click
      end

      def has_interest?(title)
        page.has_css?(".personalized-feed-preferences__seed", text: title)
      end

      def has_choice?(title)
        page.has_css?(".personalized-feed-preferences__choice", text: title)
      end

      def unhide(topic)
        find("[data-choice-id='#{topic.id}'] [data-mode=undo]").click
      end

      def has_no_choices?
        page.has_css?(
          ".personalized-feed-preferences__empty",
          text: I18n.t("js.personalized_feed.no_choices"),
        )
      end

      def close_preferences
        find(".personalized-feed-preferences__done").click
      end
    end
  end
end
