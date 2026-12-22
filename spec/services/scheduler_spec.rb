# frozen_string_literal: true

RSpec.describe PersonalizedFeed::Feed::Scheduler do
  fab!(:user) { Fabricate(:user, refresh_auto_groups: true) }

  before do
    freeze_time
    SiteSetting.personalized_feed_enabled = true
    SiteSetting.personalized_feed_allowed_groups = Group::AUTO_GROUPS[:trust_level_0].to_s
    PersonalizedFeed::Semantic::Neighbors.stubs(:model_key).returns("test-model")
  end

  describe ".request" do
    it "coalesces activity without creating a per-user preparation or delivery state" do
      10.times { described_class.request(user, warm: true) }

      expect(Jobs::PersonalizedFeedPrepare.jobs).to be_empty
      expect(PersonalizedFeed::UserState.find_by(user:)).to be_nil
      expect(PersonalizedFeed::State.processing_enabled?(user.id)).to eq(false)
      expect(
        Discourse.redis.exists?(PersonalizedFeed::State.transient_key(user.id, "snapshots")),
      ).to eq(false)
      expect(
        Discourse.redis.exists?(PersonalizedFeed::State.transient_key(user.id, "exposures")),
      ).to eq(false)

      expect(PersonalizedFeed::Feed::Metrics.summary).to include(
        eligible_users: 1,
        users: 0,
        visits: 0,
      )
      expect(Discourse.redis.ttl(PersonalizedFeed::Feed::Metrics.eligible_key)).to be_positive
      10.times { described_class.dispatch }

      expect(Jobs::PersonalizedFeedPrepare.jobs.size).to eq(1)
      expect(Jobs::PersonalizedFeedPrepare.jobs.first["queue"]).to eq("low")
    end

    it "promotes a queued warmup when the reader opens their feed" do
      described_class.request(user, warm: true)
      described_class.dispatch
      warming = Jobs::PersonalizedFeedPrepare.jobs.first["args"].first.symbolize_keys

      described_class.request(user)

      expect(Jobs::PersonalizedFeedPrepare.jobs.map { |job| job["queue"] }).to eq(%w[low default])
      Jobs::PersonalizedFeedPrepare.new.execute(warming)
      expect(PersonalizedFeed::UserState.find_by(user:)).to be_nil
      demanded = Jobs::PersonalizedFeedPrepare.jobs.last["args"].first.symbolize_keys
      Jobs::PersonalizedFeedPrepare.new.execute(demanded)
      expect(PersonalizedFeed::UserState.find_by(user:)&.inventory).to be_present
    end

    it "rejects readers when the plugin is disabled or access is denied" do
      SiteSetting.personalized_feed_enabled = false
      described_class.request(user, warm: true)
      SiteSetting.personalized_feed_enabled = true
      SiteSetting.personalized_feed_allowed_groups = ""
      described_class.request(user, warm: true)
      described_class.dispatch

      expect(Jobs::PersonalizedFeedPrepare.jobs).to be_empty
      expect(PersonalizedFeed::UserState.find_by(user:)).to be_nil
      expect(PersonalizedFeed::Feed::Metrics.summary[:eligible_users]).to eq(0)
    end

    it "lets an explicit retry replace a failure while coalescing active requests" do
      PersonalizedFeed::State.enable_processing(user)
      described_class.request(user)
      args = Jobs::PersonalizedFeedPrepare.jobs.first["args"].first.symbolize_keys
      described_class.failed(args)

      described_class.request(user)
      expect(Jobs::PersonalizedFeedPrepare.jobs.size).to eq(1)

      described_class.request(user, explicit_retry: true)
      expect(Jobs::PersonalizedFeedPrepare.jobs.size).to eq(2)
      expect(PersonalizedFeed::State.read(user.id, "preparation_error")).to be_nil

      described_class.failed(args)
      described_class.request(user, explicit_retry: true)
      expect(Jobs::PersonalizedFeedPrepare.jobs.size).to eq(2)
      expect(PersonalizedFeed::State.read(user.id, "preparation_error")).to be_nil
    end

    it "lets an explicit retry supersede a queued request whose job was lost" do
      PersonalizedFeed::State.enable_processing(user)
      described_class.request(user)
      Jobs::PersonalizedFeedPrepare.jobs.clear

      described_class.request(user, explicit_retry: true)
      expect(Jobs::PersonalizedFeedPrepare.jobs).to be_empty

      freeze_time(31.seconds.from_now)
      described_class.request(user)
      expect(Jobs::PersonalizedFeedPrepare.jobs).to be_empty

      described_class.request(user, explicit_retry: true)
      expect(Jobs::PersonalizedFeedPrepare.jobs.size).to eq(1)
      Jobs::PersonalizedFeedPrepare.new.execute(
        Jobs::PersonalizedFeedPrepare.jobs.first["args"].first.symbolize_keys,
      )
      expect(PersonalizedFeed::UserState.find_by(user:)&.inventory).to be_present
    end

    it "replaces a first preparation invalidated before execution without an explicit retry" do
      PersonalizedFeed::State.enable_processing(user)
      described_class.request(user)
      obsolete = Jobs::PersonalizedFeedPrepare.jobs.first["args"].first.symbolize_keys
      PersonalizedFeed::State.invalidate(user.id, retain_inventory: true)
      Jobs::PersonalizedFeedPrepare.new.execute(obsolete)
      described_class.request(user)
      expect(Jobs::PersonalizedFeedPrepare.jobs.size).to eq(2)
      expect(PersonalizedFeed::UserState.find_by(user:)&.inventory).to be_nil

      described_class.request(user, explicit_retry: true)
      expect(Jobs::PersonalizedFeedPrepare.jobs.size).to eq(2)
      Jobs::PersonalizedFeedPrepare.new.execute(
        Jobs::PersonalizedFeedPrepare.jobs.last["args"].first.symbolize_keys,
      )
      expect(PersonalizedFeed::UserState.find_by(user:)&.inventory).to be_present

      PersonalizedFeed::State.invalidate(user.id, retain_inventory: true)
      described_class.request(user, explicit_retry: true)
      expect(Jobs::PersonalizedFeedPrepare.jobs.size).to eq(2)
    end

    it "still prepares recommendations on sites without embeddings" do
      PersonalizedFeed::Semantic::Neighbors.stubs(:model_key).returns("unavailable")
      described_class.request(user, warm: true)
      described_class.dispatch
      expect(PersonalizedFeed::State.processing_enabled?(user.id)).to eq(true)
      expect(Jobs::PersonalizedFeedPrepare.jobs.size).to eq(1)
    end
  end

  describe ".dispatch" do
    it "warms a returning reader through ordinary site activity without recording feed exposures" do
      user.update_last_seen!

      described_class.dispatch
      args = Jobs::PersonalizedFeedPrepare.jobs.first["args"].first.symbolize_keys
      Jobs::PersonalizedFeedPrepare.new.execute(args)

      expect(PersonalizedFeed::UserState.find_by(user:)&.inventory).to be_present
      expect(
        Discourse.redis.exists?(PersonalizedFeed::State.transient_key(user.id, "snapshots")),
      ).to eq(false)
      expect(
        Discourse.redis.exists?(PersonalizedFeed::State.transient_key(user.id, "exposures")),
      ).to eq(false)
    end

    it "bounds admission and permits only one outstanding speculative job" do
      readers = [
        user,
        Fabricate(:user, refresh_auto_groups: true),
        Fabricate(:user, refresh_auto_groups: true),
      ]
      stub_const(described_class, :WARM_LIMIT, 2) do
        readers.each { |reader| described_class.request(reader, warm: true) }
        10.times { described_class.dispatch }
        expect(Jobs::PersonalizedFeedPrepare.jobs.size).to eq(1)

        Jobs::PersonalizedFeedPrepare.new.execute(
          Jobs::PersonalizedFeedPrepare.jobs.last["args"].first.symbolize_keys,
        )
        described_class.dispatch
        expect(Jobs::PersonalizedFeedPrepare.jobs.size).to eq(2)

        Jobs::PersonalizedFeedPrepare.new.execute(
          Jobs::PersonalizedFeedPrepare.jobs.last["args"].first.symbolize_keys,
        )
        described_class.dispatch
        expect(Jobs::PersonalizedFeedPrepare.jobs.size).to eq(2)
      end
    end

    it "expires pending activity instead of processing accounts after they leave" do
      described_class.request(user, warm: true)
      freeze_time(61.minutes.from_now)

      described_class.dispatch

      expect(Jobs::PersonalizedFeedPrepare.jobs).to be_empty
      expect(PersonalizedFeed::UserState.find_by(user:)).to be_nil
    end

    it "skips readers with a current inventory and respects the activity cooldown" do
      store_inventory(user.id, candidates: [])
      described_class.request(user, warm: true)
      described_class.dispatch
      expect(Jobs::PersonalizedFeedPrepare.jobs).to be_empty

      freeze_time(30.minutes.from_now)
      PersonalizedFeed::State.invalidate(user.id)
      described_class.request(user, warm: true)
      described_class.dispatch
      expect(Jobs::PersonalizedFeedPrepare.jobs).to be_empty

      freeze_time(31.minutes.from_now)
      described_class.request(user, warm: true)
      described_class.dispatch
      expect(Jobs::PersonalizedFeedPrepare.jobs.size).to eq(1)
    end

    it "checks eligibility again before enabling processing" do
      described_class.request(user, warm: true)
      SiteSetting.personalized_feed_allowed_groups = ""

      described_class.dispatch

      expect(Jobs::PersonalizedFeedPrepare.jobs).to be_empty
      expect(PersonalizedFeed::State.processing_enabled?(user.id)).to eq(false)
    end
  end
end
