# frozen_string_literal: true

RSpec.describe PersonalizedFeed::EditorialSources::Refresh do
  describe ".call" do
    fab!(:category)
    fab!(:admin)
    fab!(:staff_topic) { Fabricate(:topic_with_op, category:, user: admin) }

    it "caches eligible staff topics independently from semantic interests" do
      excluded_category = Fabricate(:category)
      Fabricate(:topic_with_op, category: excluded_category, user: admin)
      SiteSetting.personalized_feed_excluded_categories = excluded_category.id.to_s
      source = Fabricate(:personalized_feed_editorial_source, kind: :staff)

      expect { described_class.call(source) }.to change {
        PersonalizedFeed::EditorialSourceTopicCandidate.where(editorial_source: source).pluck(
          :topic_id,
        )
      }.from([]).to([staff_topic.id])
      expect(PersonalizedFeed::Interest.count).to eq(0)
    end

    it "caches topics created by members of a configured group" do
      group = Fabricate(:group)
      member = Fabricate(:user)
      Fabricate(:group_user, group:, user: member)
      group_topic = Fabricate(:topic_with_op, category:, user: member)
      source = Fabricate(:personalized_feed_editorial_source, kind: :group, group:, name: "Experts")

      expect(described_class.call(source)).to eq(1)
      expect(source.reload.topic_candidates.pluck(:topic_id)).to eq([group_topic.id])
    end
  end
end
