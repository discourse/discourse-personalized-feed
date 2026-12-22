# frozen_string_literal: true

RSpec.describe Jobs::PersonalizedFeedPrepare do
  fab!(:user) { Fabricate(:user, refresh_auto_groups: true) }

  before do
    freeze_time
    SiteSetting.personalized_feed_enabled = true
    SiteSetting.personalized_feed_allowed_groups = Group::AUTO_GROUPS[:trust_level_0].to_s
    PersonalizedFeed::Semantic::Neighbors.stubs(:model_key).returns("test-model")
    PersonalizedFeed::State.enable_processing(user)
  end

  describe "#execute" do
    it "exposes the terminal status when the notification reaches a waiting reader" do
      PersonalizedFeed::Feed::Scheduler.request(user)
      observed = nil
      PersonalizedFeed::State
        .expects(:notify)
        .with do |reader|
          observed = PersonalizedFeed::Feed::Status.call(reader)[:preparation_status]
          true
        end
      described_class.new.execute(described_class.jobs.first["args"].first.symbolize_keys)
      expect(observed).to eq("no_history")
    end

    it "retries contention with bounded delays then prepares when capacity is available" do
      2.times { |slot| Discourse.redis.set("pf:v5:prepare-slot:#{slot}", "occupied", ex: 120) }
      PersonalizedFeed::Feed::Scheduler.request(user)
      args = described_class.jobs.first["args"].first.symbolize_keys

      described_class.new.execute(args)

      retry_job = described_class.jobs.last
      expect(retry_job["at"]).to eq(15.seconds.from_now.to_f)
      expect(retry_job["args"].first["retry_attempt"]).to eq(1)
      expect(PersonalizedFeed::UserState.find_by(user:)&.inventory).to be_nil

      Discourse.redis.del("pf:v5:prepare-slot:0", "pf:v5:prepare-slot:1")
      freeze_time(15.seconds.from_now)
      described_class.new.execute(retry_job["args"].first.symbolize_keys)

      expect(PersonalizedFeed::UserState.find_by(user:)&.inventory).to be_present
      expect(described_class.jobs.size).to eq(2)
    end

    it "stops retrying and records a recoverable failure when capacity stays unavailable" do
      2.times { |slot| Discourse.redis.set("pf:v5:prepare-slot:#{slot}", "occupied", ex: 600) }
      PersonalizedFeed::Feed::Scheduler.request(user)

      4.times do
        job = described_class.jobs.last
        freeze_time(Time.at(job["at"])) if job["at"]
        described_class.new.execute(job["args"].first.symbolize_keys)
      end

      expect(described_class.jobs.size).to eq(4)
      expect(PersonalizedFeed::State.read(user.id, "preparation_error")).to include(
        revision: PersonalizedFeed::State.version(user.id),
        model: PersonalizedFeed::Feed::Retrieval.model_key,
      )
    end

    it "reserves capacity for feed visitors while speculative work is waiting" do
      Discourse.redis.set("pf:v5:prepare-slot:0", "occupied", ex: 120)
      PersonalizedFeed::Feed::Scheduler.request(user, warm: true)
      PersonalizedFeed::Feed::Scheduler.dispatch
      described_class.new.execute(described_class.jobs.first["args"].first.symbolize_keys)
      expect(PersonalizedFeed::UserState.find_by(user:)&.inventory).to be_nil

      PersonalizedFeed::Feed::Scheduler.request(user)
      described_class.new.execute(described_class.jobs.last["args"].first.symbolize_keys)

      expect(PersonalizedFeed::UserState.find_by(user:)&.inventory).to be_present
      expect(described_class.jobs.last["queue"]).to eq("default")
    end

    it "discards a delayed retry after invalidation" do
      2.times { |slot| Discourse.redis.set("pf:v5:prepare-slot:#{slot}", "occupied", ex: 120) }
      PersonalizedFeed::Feed::Scheduler.request(user)
      described_class.new.execute(described_class.jobs.first["args"].first.symbolize_keys)
      retry_args = described_class.jobs.last["args"].first.symbolize_keys
      PersonalizedFeed::State.invalidate(user.id)

      described_class.new.execute(retry_args)

      expect(described_class.jobs.size).to eq(2)
      expect(PersonalizedFeed::UserState.find_by(user:)&.inventory).to be_nil
      expect(PersonalizedFeed::State.read(user.id, "preparation_error")).to be_nil
    end

    it "discards queued work from a previous embedding model" do
      PersonalizedFeed::Feed::Scheduler.request(user)
      args = described_class.jobs.first["args"].first.symbolize_keys
      PersonalizedFeed::Semantic::Neighbors.stubs(:model_key).returns("replacement")

      described_class.new.execute(args)
      expect(PersonalizedFeed::UserState.find_by(user:)&.inventory).to be_nil
      expect(Discourse.redis.hget(PersonalizedFeed::State.key(user.id), "queued_until")).to be_nil

      PersonalizedFeed::Feed::Scheduler.request(user)
      expect(described_class.jobs.size).to eq(2)
      expect(described_class.jobs.last["args"].first["model"]).to eq(
        PersonalizedFeed::Feed::Retrieval.model_key,
      )
    end
  end
end
