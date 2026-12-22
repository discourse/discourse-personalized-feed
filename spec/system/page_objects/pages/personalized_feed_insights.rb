# frozen_string_literal: true

module PageObjects
  module Pages
    class PersonalizedFeedInsights < PageObjects::Pages::Base
      def visit
        page.visit "/admin/plugins/discourse-personalized-feed/personalized-feed"
      end

      def has_days?(count)
        page.has_css?(".personalized-feed-trend__bar", count:)
      end

      def show_period(days)
        find(
          ".personalized-feed-admin__periods label",
          text: I18n.t("js.personalized_feed.admin.days", count: days),
        ).click
      end

      def show_report(report)
        find(
          ".personalized-feed-admin__views label",
          text: I18n.t("js.personalized_feed.admin.#{report}"),
        ).click
      end

      def show_reading_table
        page.scroll_to(find(".personalized-feed-admin__table"), align: :center)
      end

      def group_reading_by_evidence
        find(
          ".personalized-feed-admin__grouping label",
          text: I18n.t("js.personalized_feed.admin.support"),
        ).click
      end

      def has_reading?(name, value)
        page.has_css?(".personalized-feed-admin__table [data-metric='#{name}']", text: value)
      end

      def has_metric?(name, value)
        page.has_css?("[data-metric='#{name}']", text: value)
      end
    end
  end
end
