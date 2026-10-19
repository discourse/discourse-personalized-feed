# frozen_string_literal: true
RSpec.describe PersonalizedFeed::Feed::Build do
  it "reports list construction and reading capture overhead" do
    PersonalizedFeed::Semantic::Neighbors.stubs(:model_key).returns("benchmark-model")
    SiteSetting.personalized_feed_enabled = true
    SiteSetting.personalized_feed_allowed_groups = Group::AUTO_GROUPS[:trust_level_0].to_s
    user = Fabricate(:user, refresh_auto_groups: true)
    categories = Array.new(4) { Fabricate(:category) }
    topics = Array.new(120) { |i| Fabricate(:topic_with_op, category: categories[i % 4]) }
    seed = topics.first
    PersonalizedFeed::State.activate(user)
    store_inventory(
      user.id,
      {
        candidates:
          topics
            .drop(1)
            .each_with_index
            .map { |t, i| { topic_id: t.id, seed_id: seed.id, score: 1.0 / Math.sqrt(i + 1) } },
        model: PersonalizedFeed::Semantic::Neighbors.model_key,
        prepared_at: Time.current.to_i,
      },
    )
    probe =
      lambda do |label, &block|
        samples =
          Array.new(3) do
            queries = []
            instances = Hash.new(0)
            sql_cb = ->(*args) do
              payload = args.last
              unless payload[:cached] || %w[SCHEMA TRANSACTION].include?(payload[:name])
                queries << payload[:sql]
              end
            end
            inst_cb = ->(*args) do
              payload = args.last
              instances[payload[:class_name]] += payload[:record_count]
            end
            started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
            ActiveSupport::Notifications.subscribed(sql_cb, /\Asql\.(active_record|mini_sql)\z/) do
              ActiveSupport::Notifications.subscribed(inst_cb, "instantiation.active_record") do
                block.call
              end
            end
            {
              ms: ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - started) * 1000).round(2),
              sql: queries.length,
              writes: queries.count { |q| q.match?(/\A\s*(INSERT|UPDATE|DELETE)/i) },
              topic_objects: instances["Topic"],
            }
          end
        puts "PF_PROBE #{label} #{samples.to_json}"
      end
    TopicQuery.new(user).list_latest
    TopicQuery.new(user).list_personalized
    probe.call("latest_list") { TopicQuery.new(user).list_latest }
    probe.call("personalized_first_page") { TopicQuery.new(user).list_personalized }
    snapshot = PersonalizedFeed::Feed::Snapshot.fetch(user)
    probe.call("personalized_page_two") do
      TopicQuery.new(user).list_personalized(snapshot: snapshot[:token], cursor: 30)
    end
    probe.call("reading_plugin_capture") do
      PersonalizedFeed::Activity::RecordReading.call(
        user_id: user.id,
        topic_id: seed.id,
        msecs: 1000,
      )
    end
    SiteSetting.personalized_feed_enabled = false
    probe.call("reading_capture_disabled_direct") do
      PersonalizedFeed::Activity::RecordReading.call(
        user_id: user.id,
        topic_id: seed.id,
        msecs: 1000,
      )
    end
    expect(
      PersonalizedFeed::UserState.find_by(user_id: user.id)&.inventory&.[](:candidates)&.size,
    ).to eq(119)
  end
end
