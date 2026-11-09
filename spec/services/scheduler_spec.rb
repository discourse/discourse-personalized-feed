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
      expect(PersonalizedFeed::State.active?(user.id)).to eq(false)
      expect(
        Discourse.redis.exists?(PersonalizedFeed::State.transient_key(user.id, "snapshots")),
      ).to eq(false)
      expect(
        Discourse.redis.exists?(PersonalizedFeed::State.transient_key(user.id, "exposures")),
      ).to eq(false)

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

    it "rejects disabled, excluded, and opted-out readers" do
      SiteSetting.personalized_feed_enabled = false
      described_class.request(user, warm: true)
      SiteSetting.personalized_feed_enabled = true
      SiteSetting.personalized_feed_allowed_groups = ""
      described_class.request(user, warm: true)
      SiteSetting.personalized_feed_allowed_groups = Group::AUTO_GROUPS[:trust_level_0].to_s
      user.custom_fields[PersonalizedFeed::OPTED_OUT_FIELD] = true
      user.save_custom_fields
      described_class.request(user, warm: true)

      described_class.dispatch

      expect(Jobs::PersonalizedFeedPrepare.jobs).to be_empty
      expect(PersonalizedFeed::UserState.find_by(user:)).to be_nil
    end

    it "lets an explicit retry replace a failure while coalescing active requests" do
      PersonalizedFeed::State.activate(user)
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
      PersonalizedFeed::State.activate(user)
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

    it "retries a first preparation invalidated before execution and keeps the successful preparation floor" do
      PersonalizedFeed::State.activate(user)
      described_class.request(user)
      obsolete = Jobs::PersonalizedFeedPrepare.jobs.first["args"].first.symbolize_keys
      PersonalizedFeed::State.invalidate(user.id, retain_inventory: true)
      Jobs::PersonalizedFeedPrepare.new.execute(obsolete)
      described_class.request(user)
      expect(Jobs::PersonalizedFeedPrepare.jobs.size).to eq(1)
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

    it "skips unavailable recommendation providers" do
      PersonalizedFeed::Semantic::Neighbors.stubs(:model_key).returns("unavailable")
      described_class.request(user, warm: true)
      described_class.dispatch
      expect(PersonalizedFeed::State.active?(user.id)).to eq(false)

      PersonalizedFeed::State.activate(user)
      described_class.request(user)
      expect(Jobs::PersonalizedFeedPrepare.jobs).to be_empty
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
      store_inventory(user.id, candidates: [], model: "test-model")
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

    it "checks eligibility again before activation" do
      described_class.request(user, warm: true)
      user.custom_fields[PersonalizedFeed::OPTED_OUT_FIELD] = true
      user.save_custom_fields

      described_class.dispatch

      expect(Jobs::PersonalizedFeedPrepare.jobs).to be_empty
      expect(PersonalizedFeed::State.active?(user.id)).to eq(false)
    end
  end
end
