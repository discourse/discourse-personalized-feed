# frozen_string_literal: true

module PersonalizedFeed
  class PageController < ::ApplicationController
    requires_plugin PLUGIN_NAME
    requires_login

    def index
      render html: "", layout: "application"
    end
  end
end
